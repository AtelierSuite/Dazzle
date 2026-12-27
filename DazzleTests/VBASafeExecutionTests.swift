import DazzleEngine
import Foundation
import Testing

@Suite("Safe VBA execution")
struct VBASafeExecutionTests {
    @Test func classMethodsResolvePrivateHelpersAndWriteBackArguments() throws {
        let caller = """
        Option Explicit
        Public Enum Mode
            ModeA = 1
        End Enum
        Const StartMode = ModeA + Offset
        Function Check()
            Dim c As New Counter
            Dim n As Long
            n = StartMode
            c.Bump n
            Check = n
        End Function
        """
        let counter = """
        Public Sub Bump(ByRef n As Long)
            n = Increment(n)
        End Sub
        Private Function Increment(ByVal n As Long)
            Increment = n + 1
        End Function
        """
        let interpreter = try VBAInterpreter(modules: [
            ("Main", .standard, caller),
            ("Counter", .classModule, counter),
            ("Constants", .standard, "Public Const Offset = 4")
        ], host: nil)
        #expect(try interpreter.run("Check").asString() == "6")
    }

    @Test func stringPositionsAndCustomFormats() throws {
        let source = """
        Function Check()
            Dim s As String
            s = "ab" & vbCrLf & "cd"
            Check = Mid(s, InStr(s, vbCrLf) + Len(vbCrLf)) & ":" & &HFF00& & ":" & Format(5, "000") & ":" & Format(DateSerial(2026, 12, 27), "yyyy-mm-dd")
        End Function
        """
        let interpreter = try VBAInterpreter(modules: [("Main", .standard, source)], host: nil)
        #expect(try interpreter.run("Check").asString() == "cd:65280:005:2026-12-27")
    }

    @Test func safePresentationEditsAndNavigation() throws {
        var deck = Presentation.blank
        deck.slides.append(Presentation.blank.slides[0])

        let frame = EMURect(points: CGRect(x: 40, y: 50, width: 200, height: 80))
        var label = SlideShape(shapeID: 10, name: "Score", kind: .shape, frame: frame)
        label.text = TextBody(paragraphs: [Paragraph(properties: ParagraphProperties(), runs: [TextRun(text: "0")])])
        var secret = SlideShape(shapeID: 11, name: "Answer", kind: .shape, frame: frame)
        secret.isHidden = true
        deck.slides[0].shapes = [label, secret]

        let source = """
        Public Sub UpdateSlide()
            Dim i As Long, total As Long
            For i = 1 To 5
                total = total + i
            Next i
            With ActivePresentation.Slides(1).Shapes("Score")
                .TextFrame.TextRange.Text = "Score: " & CStr(total)
                .Left = 100
                .Top = 120
                .Rotation = 15
                .Fill.ForeColor.RGB = RGB(255, 0, 128)
                .TextFrame.TextRange.Font.Bold = True
                .TextFrame.TextRange.Font.Size = 24
            End With
            ActivePresentation.Slides(1).Shapes("Answer").Visible = msoTrue
            ActivePresentation.Slides(1).NotesPage.Shapes(2).TextFrame.TextRange.Text = "Updated by macro"
            ActivePresentation.Slides(2).SlideShowTransition.Hidden = msoTrue
            Dim box As Object
            Set box = ActivePresentation.Slides(1).Shapes.AddTextbox(msoTextOrientationHorizontal, 10, 20, 150, 40)
            box.Name = "Badge"
            box.TextFrame.TextRange.Text = "Done"
            Debug.Print "total=" & CStr(total)
            SlideShowWindows(1).View.GotoSlide 2
        End Sub
        """
        let project = VBAProject(modules: [.init(name: "Module1", source: source)])
        let result = MacroRun("UpdateSlide", in: deck, project: project).execute()

        #expect(result.failure == nil)
        #expect(result.didModifyPresentation)
        #expect(result.output == ["total=15"])
        #expect(result.navigation == .slide(deck.slides[1].id))
        #expect(result.visibilityChanges[0]?[11] == true)

        let updatedSlide = result.presentation.slides[0]
        let score = try #require(updatedSlide.shapes.first { $0.name == "Score" })
        #expect(score.text?.plainText == "Score: 15")
        #expect(score.frame.points.minX == 100)
        #expect(score.frame.points.minY == 120)
        #expect(score.rotation == 15)
        #expect(score.fill == .solid(.rgb(0xFF0080)))
        #expect(score.text?.paragraphs.first?.runs.first?.properties.isBold == true)
        #expect(score.text?.paragraphs.first?.runs.first?.properties.size == 2400)

        let answer = try #require(updatedSlide.shapes.first { $0.name == "Answer" })
        #expect(answer.isHidden == false)
        let badge = try #require(updatedSlide.shapes.first { $0.name == "Badge" })
        #expect(badge.text?.plainText == "Done")
        #expect(updatedSlide.notes == "Updated by macro")
        #expect(result.presentation.slides[1].isHidden == true)
    }

    @Test func safeObjectsAndSandboxedHelpers() {
        let deck = Presentation.blank
        let source = """
        Public Sub Helpers()
            Dim dict As Object
            Set dict = CreateObject("Scripting.Dictionary")
            dict.Add "k", 42
            Dim re As Object
            Set re = CreateObject("VBScript.RegExp")
            re.Pattern = "[0-9]+"
            Debug.Print CStr(dict("k")) & ":" & CStr(re.Test("abc123")) & ":" & Environ("PATH")
        End Sub
        """
        let project = VBAProject(modules: [.init(name: "Module1", source: source)])
        let result = MacroRun("Helpers", in: deck, project: project).execute()

        #expect(result.failure == nil)
        #expect(result.output == ["42:True:"])
    }

    @Test func safeURLConfirmationInShellAndFollowHyperlink() {
        let deck = Presentation.blank
        let source = """
        Public Sub OpenWeb()
            Shell "https://example.com"
            ActivePresentation.FollowHyperlink "mailto:hello@example.com"
        End Sub
        """
        let project = VBAProject(modules: [.init(name: "Module1", source: source)])

        var denied = MacroRun("OpenWeb", in: deck, project: project)
        #expect(denied.execute().prompt == .openLink(URL(string: "https://example.com")!))
        denied.answer(MacroAnswer(button: 2))
        #expect(denied.execute().failure != nil)

        var allowed = MacroRun("OpenWeb", in: deck, project: project)
        allowed.answer(MacroAnswer(button: 1))
        #expect(allowed.execute().prompt == .openLink(URL(string: "mailto:hello@example.com")!))
        allowed.answer(MacroAnswer(button: 1))
        let done = allowed.execute()
        #expect(done.failure == nil && done.prompt == nil)
    }

    @Test func blocksUnsafeActions() {
        let deck = Presentation.blank
        let cases: [(String, String)] = [
            ("ShellCommand", """
            Public Sub Run()
                Shell "cmd.exe /c calc.exe"
            End Sub
            """),
            ("ShellFileURL", """
            Public Sub Run()
                Shell "file:///etc/passwd"
            End Sub
            """),
            ("ShellJavaScript", """
            Public Sub Run()
                Shell "javascript:alert(1)"
            End Sub
            """),
            ("ActiveXWScript", """
            Public Sub Run()
                Dim s As Object
                Set s = CreateObject("WScript.Shell")
            End Sub
            """),
            ("ActiveXFSO", """
            Public Sub Run()
                Dim f As Object
                Set f = CreateObject("Scripting.FileSystemObject")
            End Sub
            """),
            ("GetObjectBlocked", """
            Public Sub Run()
                Dim o As Object
                Set o = GetObject("winmgmts:")
            End Sub
            """),
            ("DeclareBlocked", """
            Private Declare PtrSafe Function BeepAPI Lib "kernel32" (ByVal dwFreq As Long, ByVal dwDuration As Long) As Long
            Public Sub Run()
                BeepAPI 440, 100
            End Sub
            """),
            ("FileOpenBlocked", """
            Public Sub Run()
                Open "/etc/passwd" For Input As #1
            End Sub
            """),
            ("KillBlocked", """
            Public Sub Run()
                Kill "secret.txt"
            End Sub
            """),
            ("InfiniteLoopGuard", """
            Public Sub Run()
                Do While True
                Loop
            End Sub
            """),
        ]

        for (name, source) in cases {
            let project = VBAProject(modules: [.init(name: "Module1", source: source)])
            let result = MacroRun("Run", in: deck, project: project).execute()
            #expect(result.failure != nil, "Expected \(name) to be blocked")
            #expect(result.prompt == nil, "Expected \(name) to ask nothing")
        }
    }

    private func run(_ body: String, helpers: String = "") -> MacroRun {
        var deck = Presentation.blank
        deck.slides[0].shapes = [SlideShape(
            shapeID: 10, name: "Box", kind: .shape, frame: EMURect(points: CGRect(x: 40, y: 50, width: 200, height: 80)))]
        let source = "Public Sub Run()\n\(body)\nEnd Sub\n\(helpers)"
        return MacroRun("Run", in: deck, project: VBAProject(modules: [.init(name: "Module1", source: source)]))
    }

    @Test func survivesHostileMacros() {
        let box = "ActivePresentation.Slides(1).Shapes(1)"
        let nested = String(repeating: "(", count: 20_000) + "1" + String(repeating: ")", count: 20_000)
        let blocks = String(repeating: "If True Then\n", count: 5_000) + String(repeating: "End If\n", count: 5_000)
        let failing: [(String, String)] = [
            ("Recurse 1", "Sub Recurse(n)\nRecurse n + 1\nEnd Sub"),
            ("\(box).TextFrame.TextRange.Font.Size = 1E+300", ""),
            ("\(box).Left = 1E+300", ""),
            ("\(box).Rotation = 1E+300 * 1E+300", ""),
            ("Dim s\ns = String(9000000000000000000, \"x\")", ""),
            ("Dim s\ns = Space(9000000000000000000)", ""),
            ("Dim a()\nReDim a(9000000000000000000)", ""),
            ("Dim a()\nReDim a(-9000000000000000000 To 9000000000000000000)", ""),
            ("Dim n\nn = CLngLng(9223372036854775807#)", ""),
            ("Dim n\nn = DateAdd(\"yyyy\", 1E+18, Now)", ""),
            ("Dim n\nn = DateDiff(\"s\", 0, 1E+300)", ""),
            ("Dim n\nn = \(nested)", ""),
            ("Dim n\nn = \(String(repeating: "Not ", count: 20_000))1", ""),
            ("Dim n\nn = \(String(repeating: "-", count: 20_000))1", ""),
            ("Dim n\nn = \(String(repeating: "1 + ", count: 20_000))1", ""),
            (blocks, ""),
            ("Dim s\ns = \"a\"\nDo\ns = s & s\nLoop", ""),
            ("Dim c, s\nSet c = New Collection\nDo\nc.Add String(900000, \"x\")\nLoop", ""),
            ("Do\nMsgBox \"again\"\nLoop", ""),
        ]
        for (body, helpers) in failing {
            var macro = run(body, helpers: helpers)
            var result = macro.execute()
            while result.prompt != nil {
                macro.answer(MacroAnswer(button: 1))
                result = macro.execute()
            }
            #expect(result.failure != nil, "Expected a failure from \(body.prefix(60))")
            #expect(!result.didModifyPresentation)
        }
        for body in [
            "Debug.Print Mid(\"abc\", 2, \(Int.max))", "Debug.Print Abs(-9223372036854775807 - 1)",
            "Debug.Print Year(1E+300)", "Debug.Print FormatNumber(1, \(Int.max))",
            "Debug.Print InStrRev(String(900000, \"a\"), String(400000, \"a\") & \"b\")",
            "Debug.Print String(900000, \"a\") Like \"*a*b\"", "Debug.Print Len(Replace(String(900000, \"a\"), \"a\", \"b\"))",
        ] {
            #expect(run(body).execute().failure == nil, "Expected \(body) to finish")
        }
    }

    @Test func searchesText() {
        let result = run("""
        Debug.Print InStr("abcabc", "ca") & InStr(3, "abcabc", "B", vbTextCompare) & InStr("abc", "x")
        Debug.Print InStrRev("abcabc", "bc") & InStrRev("abcabc", "bc", 5) & InStrRev("aaa", "aa") & InStrRev("abc", "x")
        Debug.Print Replace("aXbxc", "x", "--", 1, -1, vbTextCompare) & Replace("aaaa", "aa", "b", 2) & Replace("aaa", "a", "b", 1, 2)
        Debug.Print Join(Split("a,b,c", ","), "|") & Join(Split("a,b,c", ",", 2), "|") & Join(Split("abc", ""), "|")
        Debug.Print ("a-b" Like "[a-c]-?") & ("a5" Like "a#") & ("ab" Like "[!a]*") & ("aXbXc" Like "a*X?")
        """).execute()
        #expect(result.failure == nil)
        #expect(result.output == ["350", "5220", "a--b--cbabba", "a|b|ca|b,cabc", "TrueTrueFalseTrue"])
    }

    @Test func stopsOnTime() {
        var loop = run("Dim s, i\ns = String(900000, \"a\")\nFor i = 1 To 200000\nLen s & \"a\"\nNext")
        loop.timeLimit = 0.5
        let began = Date()
        #expect(loop.execute().failure != nil)
        #expect(Date().timeIntervalSince(began) < 4)
    }

    @Test func promptsReplayTheSameRun() {
        var macro = run("""
        Dim n, name
        n = Int(Rnd * 1000000)
        name = InputBox("Name?", "Quiz", "Me")
        If MsgBox("Hello " & name & " " & n, vbYesNo, "Quiz") = vbYes Then
            ActivePresentation.Slides(1).Shapes("Box").Name = name & n
        End If
        """)
        #expect(macro.execute().prompt == .input(text: "Name?", title: "Quiz", defaultText: "Me"))
        macro.answer(MacroAnswer(button: 1, text: "Neon"))
        let asked = macro.execute()
        guard case .message(let text, "Quiz", [.yes, .no])? = asked.prompt else {
            Issue.record("Expected a question")
            return
        }
        #expect(!asked.didModifyPresentation)
        #expect(macro.execute().prompt == asked.prompt)
        macro.answer(MacroAnswer(button: 6))
        let done = macro.execute()
        #expect("Hello " + done.presentation.slides[0].shapes[0].name == text.replacingOccurrences(of: "Neon ", with: "Neon"))
    }

    @Test func failuresUndoEverything() {
        let result = run("""
        ActivePresentation.Slides(1).Shapes("Box").Visible = False
        ActivePresentation.Slides(1).Shapes("Box").Name = "Changed"
        SlideShowWindows(1).View.Last
        Shell "cmd"
        """).execute()
        #expect(result.failure != nil)
        #expect(result.presentation.slides[0].shapes[0].name == "Box")
        #expect(!result.didModifyPresentation && result.navigation == nil && result.visibilityChanges.isEmpty)
    }

    @Test func passesTheClickedShape() {
        let frame = EMURect(points: CGRect(x: 40, y: 50, width: 200, height: 80))
        let member = SlideShape(shapeID: 12, name: "Member", kind: .shape, frame: frame)
        let group = SlideShape(shapeID: 11, name: "Group", kind: .group(.init(childFrame: frame, children: [member])), frame: frame)
        var deck = Presentation.blank
        deck.slides[0].shapes = [SlideShape(shapeID: 10, name: "Box", kind: .shape, frame: frame), group]
        let project = VBAProject(modules: [.init(name: "Module1", source: """
        Public Sub Clicked(oShp As Shape)
            oShp.TextFrame.TextRange.Text = oShp.Name & " clicked"
            oShp.Fill.ForeColor.RGB = RGB(1, 2, 3)
        End Sub
        """)])
        for reference in ["Clicked", "Module1.Clicked", "Deck.pptm!Module1.Clicked", "Deck.pptm!Clicked", "VBAProject.Module1.Clicked"] {
            for (id, name) in [(10, "Box"), (12, "Member")] {
                let result = MacroRun(reference, in: deck, project: project, clickedShapeID: id).execute()
                #expect(result.failure == nil)
                let shape = result.presentation.slides[0].shapes.flatMap(\.flattened).first { $0.shapeID == id }
                #expect(shape?.text?.plainText == "\(name) clicked")
                #expect(shape?.fill == .solid(.rgb(0x010203)))
            }
        }
    }

    @Test func keepsTheSlideshowsOwnVisibilityOut() {
        var deck = Presentation.blank
        let frame = EMURect(points: CGRect(x: 40, y: 50, width: 200, height: 80))
        deck.slides[0].shapes = [10, 11].map { SlideShape(shapeID: $0, name: "S\($0)", kind: .shape, frame: frame) }
        let project = VBAProject(modules: [.init(name: "Module1", source: """
        Sub Run()
            With ActivePresentation.Slides(1)
                Debug.Print .Shapes(1).Visible & .Shapes(2).Visible
                .Shapes(2).Visible = Not .Shapes(2).Visible
            End With
        End Sub
        """)])
        let result = MacroRun("Run", in: deck, project: project, visibility: [10: false, 11: false]).execute()
        #expect(result.output == ["00"])
        #expect(result.presentation.slides[0].shapes.map(\.isHidden) == [false, false])
        #expect(result.visibilityChanges == [0: [11: true]])
    }
}
