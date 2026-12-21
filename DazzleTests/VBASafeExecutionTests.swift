import DazzleEngine
import Foundation
import Testing

@Suite("Safe VBA execution")
struct VBASafeExecutionTests {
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
        let result = deck.runMacro("UpdateSlide", project: project, slideIndex: 0)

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
            SendKeys "hello"
        End Sub
        """
        let project = VBAProject(modules: [.init(name: "Module1", source: source)])
        let result = deck.runMacro("Helpers", project: project)

        #expect(result.failure == nil)
        #expect(result.output == ["42:True:"])
        #expect(result.sendKeys == ["hello"])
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

        let denied = deck.runMacro("OpenWeb", project: project, interaction: VBAInteraction(openURL: { _ in false }))
        #expect(denied.failure != nil)
        #expect(denied.openURLs.isEmpty)

        let allowed = deck.runMacro("OpenWeb", project: project, interaction: VBAInteraction(openURL: { _ in true }))
        #expect(allowed.failure == nil)
        #expect(allowed.openURLs.map(\.absoluteString) == ["https://example.com", "mailto:hello@example.com"])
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
            let result = deck.runMacro(
                "Run",
                project: project,
                interaction: VBAInteraction(openURL: { _ in true }),
                statementLimit: 1_000
            )
            #expect(result.failure != nil, "Expected \(name) to be blocked")
            #expect(result.openURLs.isEmpty, "Expected \(name) to open no URLs")
        }
    }
}
