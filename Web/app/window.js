// The presentation window: menu bar, toolbar, find bar, the slide navigator,
// the slide being edited with its notes below, the inspector, the status bar,
// and the start screen shown when nothing is open. Every change goes through
// the engine; this keeps the window in step with what it reports.

import { t, language } from "./i18n.js";
import * as files from "./files.js";
import * as storage from "./storage.js";
import { attachMenuBar, attachToolbarOverflow, openMenu } from "../design/menus.js";
import { dismissSheet } from "../design/sheets.js";
import { MediaStore, SlideDrawer, applyFrame, substituteFor } from "./slide.js";
import { installedFamilies, isInstalled } from "./fonts.js";
import { SlideCanvas } from "./canvas.js";
import { SlideNavigator } from "./navigator.js";
import { Inspector, escapeHTML, readSetting, writeSetting } from "./inspector.js";
import { Slideshow, hasSecondDisplay, sceneMedia } from "./slideshow.js";
import { PAGE_LAYOUTS, RESOLUTIONS, SlideRasteriser, canMakeMovies, encodeImage, layoutPages, makeMovie, zip } from "./export.js";
import { closeTablePicker, openTablePicker } from "./table-picker.js";

const isApple = /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent);
/** Dazzle for iPhone, iPad and Mac: one App Store listing, opened in the visitor's own storefront. */
const APP_STORE_URL = "https://apps.apple.com/app/id6819683894";
const SOURCE_CODE_URL = "https://github.com/AtelierSuite/Dazzle";
/** Which Apple app to offer: "ios" on an iPhone or iPad, "mac" on a Mac, null elsewhere. */
const appStorePlatform = (() => {
  const agent = navigator.userAgent;
  if (/iPhone|iPad|iPod/.test(agent)) return "ios";
  if (/Macintosh/.test(agent)) return navigator.maxTouchPoints > 1 ? "ios" : "mac";
  return null;
})();
const AUTOSAVE_DELAY = 1500;
const ZOOMS = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3];

const ICONS = {
  undo: '<path d="M5 4L2 7l3 3M2 7h7.5a3.5 3.5 0 010 7H7" fill="none" stroke="currentColor" stroke-width="1.5"/>',
  redo: '<path d="M11 4l3 3-3 3M14 7H6.5a3.5 3.5 0 000 7H9" fill="none" stroke="currentColor" stroke-width="1.5"/>',
  play: '<path d="M4.5 2.5v11l9-5.5z"/>',
  slide: '<rect x="1.75" y="3.25" width="12.5" height="9.5" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M8 5.5v5M5.5 8h5" stroke="currentColor" stroke-width="1.5"/>',
  textBox: '<path d="M3 3.5h10M8 3.5v10M6 13.5h4" fill="none" stroke="currentColor" stroke-width="1.5"/>',
  shape: '<circle cx="5.5" cy="10.5" r="3.75" fill="none" stroke="currentColor" stroke-width="1.5"/><rect x="7.25" y="1.75" width="7" height="7" fill="none" stroke="currentColor" stroke-width="1.5"/>',
  table: '<rect x="1.75" y="2.75" width="12.5" height="10.5" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M2 6.5h12M2 10h12M6 3v10" stroke="currentColor" stroke-width="1.2"/>',
  chart: '<path d="M2.5 13.5h11" stroke="currentColor" stroke-width="1.5"/><path d="M3.5 12V8h2.5v4zM7 12V4h2.5v8zM10.5 12V6.5H13V12z"/>',
  picture: '<rect x="1.75" y="2.75" width="12.5" height="10.5" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M2.5 12l3.5-4 2.5 2.5L10.5 8l3 4" fill="none" stroke="currentColor" stroke-width="1.3"/><circle cx="10.5" cy="5.5" r="1.1"/>',
  movie: '<rect x="1.75" y="3.25" width="9" height="9.5" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M11 7l3.5-2.25v6.5L11 9z" fill="none" stroke="currentColor" stroke-width="1.3"/>',
  search: '<circle cx="7" cy="7" r="4.25" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M10.2 10.2L14 14" stroke="currentColor" stroke-width="1.5"/>',
  inspector: '<rect x="1.75" y="2.75" width="12.5" height="10.5" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M10 3v10" stroke="currentColor" stroke-width="1.5"/>',
  navigator: '<rect x="1.75" y="2.75" width="12.5" height="10.5" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M6 3v10" stroke="currentColor" stroke-width="1.5"/>',
  notes: '<rect x="1.75" y="2.75" width="12.5" height="10.5" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M2 9.5h12" stroke="currentColor" stroke-width="1.5"/>',
  chevronDown: '<path d="M4 6l4 4 4-4" fill="none" stroke="currentColor" stroke-width="1.5"/>',
  chevronUp: '<path d="M4 10l4-4 4 4" fill="none" stroke="currentColor" stroke-width="1.5"/>',
  close: '<path d="M4 4l8 8M12 4l-8 8" stroke="currentColor" stroke-width="1.5"/>',
  info: '<path d="M8 1a7 7 0 100 14A7 7 0 008 1zm.75 10.5h-1.5V7h1.5zM8 5.75a1 1 0 110-2 1 1 0 010 2z"/>',
  warning: '<path d="M8 1L.5 15h15zm.75 11.5h-1.5V11h1.5zm0-2.5h-1.5V6h1.5z"/>',
  error: '<path d="M8 1a7 7 0 100 14A7 7 0 008 1zm3 9.6L10.6 11 8 8.4 5.4 11 5 10.6 7.6 8 5 5.4 5.4 5 8 7.6 10.6 5l.4.4L8.4 8z"/>',
  presentation: '<rect x="1.75" y="2.25" width="12.5" height="8.5" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M8 11v3M5 14h6" stroke="currentColor" stroke-width="1.5"/>',
  download: '<path d="M8 2v8M4.5 6.5L8 10l3.5-3.5M2.5 11v2.5h11V11" fill="none" stroke="currentColor" stroke-width="1.5"/>',
};

const icon = (name, extra = "") => `<svg class="ds-icon ${extra}" viewBox="0 0 16 16" aria-hidden="true">${ICONS[name]}</svg>`;

/**
 * A shortcut as the platform writes it: ⇧⌘S on Apple devices, Ctrl+Shift+S elsewhere.
 * `control` ones (⌃⌘) are only the Mac's: elsewhere Ctrl is already the command key.
 */
function shortcut(key, { shift = false, alt = false, control = false } = {}) {
  if (isApple) return `${control ? "⌃" : ""}${alt ? "⌥" : ""}${shift ? "⇧" : ""}⌘${key}`;
  if (control) return undefined;
  return `Ctrl+${shift ? "Shift+" : ""}${alt ? "Alt+" : ""}${key}`;
}

/** Reads a picture's size and kind in the browser, re-encoding what PowerPoint can't read as PNG. */
async function preparePicture(bytes, name = "") {
  const blob = new Blob([bytes]);
  let bitmap;
  try {
    bitmap = await createImageBitmap(blob);
  } catch {
    // SVG and others createImageBitmap won't take.
    bitmap = await new Promise((resolve) => {
      const image = new Image();
      const url = URL.createObjectURL(new Blob([bytes], { type: /\.svg$/i.test(name) ? "image/svg+xml" : "" }));
      image.onload = () => {
        URL.revokeObjectURL(url);
        resolve(image);
      };
      image.onerror = () => {
        URL.revokeObjectURL(url);
        resolve(null);
      };
      image.src = url;
    });
  }
  if (!bitmap) return null;
  const width = bitmap.naturalWidth ?? bitmap.width;
  const height = bitmap.naturalHeight ?? bitmap.height;
  const isPNG = bytes[0] === 0x89 && bytes[1] === 0x50;
  const isJPEG = bytes[0] === 0xff && bytes[1] === 0xd8;
  const isGIF = bytes[0] === 0x47 && bytes[1] === 0x49;
  if (isPNG || isJPEG || isGIF) return { bytes, ext: isPNG ? "png" : isJPEG ? "jpeg" : "gif", w: width, h: height };
  // Anything else, such as HEIC, WebP or SVG, goes in as PNG, which every reader takes.
  const canvas = document.createElement("canvas");
  canvas.width = width;
  canvas.height = height;
  canvas.getContext("2d").drawImage(bitmap, 0, 0);
  const png = await new Promise((resolve) => canvas.toBlob(resolve, "image/png"));
  return png ? { bytes: new Uint8Array(await png.arrayBuffer()), ext: "png", w: width, h: height } : null;
}

/** A movie's first frame as PNG, and its size. */
function prepareMovie(bytes, type) {
  return new Promise((resolve) => {
    const video = document.createElement("video");
    const url = URL.createObjectURL(new Blob([bytes], { type }));
    video.muted = true;
    video.preload = "auto";
    video.src = url;
    video.addEventListener("loadeddata", () => {
      video.currentTime = Math.min(0.1, video.duration || 0);
    }, { once: true });
    video.addEventListener("seeked", () => {
      const canvas = document.createElement("canvas");
      canvas.width = video.videoWidth || 640;
      canvas.height = video.videoHeight || 360;
      canvas.getContext("2d").drawImage(video, 0, 0, canvas.width, canvas.height);
      canvas.toBlob(async (png) => {
        URL.revokeObjectURL(url);
        resolve(png ? { poster: new Uint8Array(await png.arrayBuffer()), w: canvas.width, h: canvas.height } : null);
      }, "image/png");
    }, { once: true });
    video.addEventListener("error", () => {
      URL.revokeObjectURL(url);
      resolve(null);
    }, { once: true });
  });
}

export class PresentationWindow {
  /** @param {HTMLElement} root @param {import("./engine-client.js").EngineClient} engine */
  constructor(root, engine) {
    this.root = root;
    this.engine = engine;
    this.document = null; // { id, name, handle? }
    this.autosaveTimer = null;
    this.look = {};
    this.media = new MediaStore(engine);
    this.build();
    this.canvas = new SlideCanvas(this.root.querySelector(".app__canvas"), engine, this.media);
    this.canvas.element.setAttribute("aria-label", t("Mac.Canvas.Accessibility"));
    this.navigator = new SlideNavigator(this.root.querySelector(".app__navigator"), engine, this.media, {
      t, menu: (ids) => this.slideMenu(ids), sectionMenu: (id) => this.sectionMenu(id),
    });
    this.inspector = new Inspector(this.root.querySelector(".app__inspector"), engine, {
      t, language, stage: this.canvas.stage, run: (command) => this.run(command), ask: { scaling: () => this.askScaling() },
    });
    this.slideshow = new Slideshow(this.root, engine, this.media, { t, language });
    this.bindEngine();
    this.bindKeyboard();
    this.applyAppearance(readSetting("appearance", ""));
    const narrow = matchMedia("(max-width: 720px)").matches;
    this.setPanelVisible("inspector", readSetting("inspector", "1") === "1" && !narrow, { remember: false });
    this.setPanelVisible("navigator", readSetting("navigator", "1") === "1", { remember: false });
    this.setPanelVisible("notes", readSetting("notes", "1") === "1", { remember: false });

    files.onLaunchFiles((file) => file && this.openFile(file));
    files.onDroppedFiles(document.body, (file, where) => file && this.dropped(file, where), (hovering) => {
      this.root.classList.toggle("is-dropping", hovering);
    });
    window.addEventListener("beforeunload", (event) => {
      if (this.hasUnkeptChanges) {
        event.preventDefault();
        event.returnValue = "";
      }
    });
  }

  // MARK: - Building

  build() {
    this.root.className = "app ds-window";
    this.root.innerHTML = `
      <div class="ds-menu-bar" id="menu-bar"></div>
      <div class="ds-toolbar" id="toolbar">
        <div class="ds-toolbar__title" data-overflow="never"><span class="app__title"></span><span class="ds-toolbar__subtitle app__subtitle"></span></div>
        <div class="ds-toolbar__separator"></div>
        <button class="ds-button ds-button--ghost ds-button--icon" data-command="toggleNavigator">${icon("navigator")}</button>
        <button class="ds-button ds-button--ghost ds-button--icon" data-command="undo">${icon("undo")}</button>
        <button class="ds-button ds-button--ghost ds-button--icon" data-command="redo">${icon("redo")}</button>
        <div class="ds-toolbar__separator"></div>
        <button class="ds-button ds-button--ghost ds-button--icon" data-menu="newSlide">${icon("slide")}</button>
        <button class="ds-button ds-button--ghost ds-button--icon" data-command="insertTextBox">${icon("textBox")}</button>
        <button class="ds-button ds-button--ghost ds-button--icon" data-menu="shape">${icon("shape")}</button>
        <button class="ds-button ds-button--ghost ds-button--icon" data-command="insertTable">${icon("table")}</button>
        <button class="ds-button ds-button--ghost ds-button--icon" data-menu="chart">${icon("chart")}</button>
        <button class="ds-button ds-button--ghost ds-button--icon" data-command="insertPicture">${icon("picture")}</button>
        <button class="ds-button ds-button--ghost ds-button--icon" data-command="insertMovie">${icon("movie")}</button>
        <div class="ds-toolbar__separator"></div>
        <div class="ds-segmented ds-segmented--xs ds-segmented--icons app__text-tools" role="group" data-overflow-label="${escapeHTML(t("Format.Section.Text"))}" aria-label="${escapeHTML(t("Format.Section.Text"))}">
          <button class="ds-segmented__segment" data-command="bold" aria-pressed="false"><strong>B</strong></button>
          <button class="ds-segmented__segment" data-command="italic" aria-pressed="false"><em>I</em></button>
          <button class="ds-segmented__segment" data-command="underline" aria-pressed="false"><u>U</u></button>
        </div>
        <div class="ds-toolbar__spacer"></div>
        <button class="ds-button ds-button--ghost ds-button--icon" data-command="find">${icon("search")}</button>
        <button class="ds-button ds-button--ghost ds-button--icon" data-command="toggleNotes">${icon("notes")}</button>
        <button class="ds-button ds-button--bordered ds-button--xs app__play" data-command="play" data-overflow="never">${icon("play")}<span></span></button>
        <button class="ds-button ds-button--ghost ds-button--icon" data-command="toggleInspector" data-overflow="never" id="inspector-toggle">${icon("inspector")}</button>
      </div>
      <nav class="ds-source-list app__navigator" aria-label="${escapeHTML(t("Mac.Navigator.Accessibility"))}"></nav>
      <div class="ds-window__accessory app__accessory">
        <form class="app__find" hidden>
          <span class="ds-search ds-search--xs app__find-field">${icon("search", "ds-search__icon")}<input class="ds-search__input app__find-input" type="search" spellcheck="false" autocomplete="off"></span>
          <span class="ds-caption ds-numeric app__find-count" aria-live="polite"></span>
          <button class="ds-button ds-button--ghost ds-button--icon ds-button--xs" type="button" data-find="previous">${icon("chevronUp")}</button>
          <button class="ds-button ds-button--ghost ds-button--icon ds-button--xs" type="button" data-find="next">${icon("chevronDown")}</button>
          <label class="ds-check app__find-option"><input type="checkbox" data-find-option="matchCase"><span></span></label>
          <label class="ds-check app__find-option"><input type="checkbox" data-find-option="wholeWords"><span></span></label>
          <input class="ds-text-input ds-text-input--xs app__replace-input" spellcheck="false" autocomplete="off">
          <button class="ds-button ds-button--bordered ds-button--xs" type="button" data-find="replace"></button>
          <button class="ds-button ds-button--bordered ds-button--xs" type="button" data-find="replaceAll"></button>
          <button class="ds-button ds-button--ghost ds-button--xs" type="button" data-find="done"></button>
        </form>
        <div class="app__banners" aria-live="polite"></div>
      </div>
      <div class="ds-window__content app__content">
        <div class="app__editor">
          <div class="app__canvas" aria-label="${escapeHTML(t("Mac.Canvas.Accessibility"))}"></div>
          <div class="app__notes-divider" role="separator" aria-orientation="horizontal"></div>
          <div class="app__notes"><textarea class="ds-document-content app__notes-input" spellcheck="true"></textarea></div>
        </div>
        <section class="app__start" hidden></section>
        <div class="app__drop" aria-hidden="true"><p class="ds-heading-03"></p></div>
      </div>
      <div class="ds-status-bar app__status">
        <span class="app__status-slide ds-numeric"></span>
        <span class="ds-status-bar__spacer"></span>
        <span class="ds-popup ds-popup--xs app__zoom"><select class="ds-popup__select" aria-label="${escapeHTML(t("Mac.Toolbar.Zoom"))}">
          <option value="fit">${escapeHTML(t("Menu.View.ZoomToFit"))}</option>
          ${ZOOMS.map((z) => `<option value="${z}">${Math.round(z * 100)}%</option>`).join("")}
        </select>${icon("chevronDown", "ds-popup__chevron")}</span>
      </div>
      <aside class="ds-inspector ds-on-layer app__inspector" aria-label="${escapeHTML(t("Web.Inspector.Title"))}"></aside>`;

    this.titleElement = this.root.querySelector(".app__title");
    this.subtitleElement = this.root.querySelector(".app__subtitle");
    this.start = this.root.querySelector(".app__start");
    this.banners = this.root.querySelector(".app__banners");
    this.notes = this.root.querySelector(".app__notes-input");
    this.zoomSelect = this.root.querySelector(".app__zoom select");
    this.root.querySelector(".app__drop p").textContent = t("Web.Drop");
    this.notes.placeholder = t("Mac.Notes.Placeholder");
    this.notes.setAttribute("aria-label", t("Panel.Notes.Title"));
    this.root.querySelector(".app__play span").textContent = t("Toolbar.Play");

    this.buildToolbar();
    this.buildMenus();
    this.buildFind();
    this.buildNotes();
    this.zoomSelect.value = "fit";
    this.zoomSelect.addEventListener("change", () => this.canvas.setZoom(this.zoomSelect.value === "fit" ? "fit" : Number(this.zoomSelect.value)));
  }

  buildToolbar() {
    const toolbar = this.root.querySelector("#toolbar");
    const labels = {
      undo: t("Toolbar.Undo"), redo: t("Toolbar.Redo"), bold: t("Format.Bold"), italic: t("Format.Italic"), underline: t("Format.Underline"),
      insertTextBox: t("ActionBar.TextBox"), insertTable: t("ActionBar.Table"), insertPicture: t("ActionBar.Photo"), insertMovie: t("Mac.Toolbar.Media"),
      find: t("Toolbar.Find"), toggleInspector: t("Menu.View.Inspector"), toggleNavigator: t("Menu.View.Navigator"), toggleNotes: t("Menu.View.Notes"),
      play: t("Toolbar.Play"), newSlide: t("Slide.New"), shape: t("ActionBar.Shape"), chart: t("ActionBar.Chart"),
    };
    for (const button of toolbar.querySelectorAll("[data-command], [data-menu]")) {
      const label = labels[button.dataset.command ?? button.dataset.menu];
      button.title = label;
      button.setAttribute("aria-label", label);
      // Keep the selection in the text being typed while a button is pressed.
      button.addEventListener("mousedown", (event) => event.preventDefault());
      if (button.dataset.command) button.addEventListener("click", () => this.run(button.dataset.command));
      else button.addEventListener("click", () => openMenu(this.toolbarMenu(button.dataset.menu), button, { opener: button }));
    }
    toolbar.hidden = readSetting("toolbar", "1") === "0";
    this.toolbarItems = [...toolbar.querySelectorAll(":scope > button, :scope > .app__text-tools")].map((item) => {
      const key = "toolbar." + (item.dataset.command ?? item.dataset.menu ?? "text");
      item.toggleAttribute("data-excluded", readSetting(key, "1") === "0");
      return {
        label: item.getAttribute("aria-label"),
        get checked() { return !item.hasAttribute("data-excluded"); },
        action: () => {
          const excluded = item.toggleAttribute("data-excluded");
          writeSetting(key, excluded ? "0" : "1");
          this.toolbarOverflow.layout();
        },
      };
    });
    this.toolbarOverflow = attachToolbarOverflow(toolbar, { label: t("Toolbar.More"), before: toolbar.querySelector(".app__play") });
  }

  toolbarMenu(name) {
    if (name === "newSlide") return this.layoutItems();
    if (name === "shape") return this.shapeItems();
    return this.chartItems();
  }

  /** Play ▸ Play Custom Show: each of the presentation's custom shows. */
  customShowItems() {
    const shows = this.engine.info?.customShows ?? [];
    if (!shows.length) return [{ label: t("CustomShow.None"), disabled: true }];
    return shows.map((show) => ({ label: show.name, disabled: !show.slides.length, action: () => this.play(null, { customShow: show.id }) }));
  }

  layoutItems() {
    // In master view, what is added is a layout.
    if (this.engine.state?.masterView) return [this.item("newSlide")];
    return (this.engine.info?.layouts ?? []).map((layout) => ({ label: layout.name, action: () => this.engine.call("addSlide", { layout: layout.path }) }));
  }

  shapeItems() {
    return (this.engine.info?.choices?.shapes ?? []).map((shape) => ({ label: shape.label, action: () => this.engine.call("insertShape", { preset: shape.preset }) }));
  }

  chartItems() {
    return (this.engine.info?.choices?.charts ?? []).map((chart) => ({ label: chart.label, action: () => this.engine.call("insertChart", { kind: chart.kind }) }));
  }

  buildFind() {
    const form = this.root.querySelector(".app__find");
    this.findForm = form;
    this.findInput = form.querySelector(".app__find-input");
    this.replaceInput = form.querySelector(".app__replace-input");
    this.findInput.placeholder = t("Find.Placeholder");
    this.findInput.ariaLabel = t("Find.Placeholder");
    this.replaceInput.placeholder = t("Find.ReplacePlaceholder");
    this.replaceInput.ariaLabel = t("Find.ReplacePlaceholder");
    form.querySelector('[data-find-option="matchCase"] + span').textContent = t("Find.MatchCase");
    form.querySelector('[data-find-option="wholeWords"] + span').textContent = t("Find.WholeWords");
    const labels = {
      previous: t("Menu.Edit.Find.Previous"), next: t("Menu.Edit.Find.Next"), replace: t("Find.Replace"),
      replaceAll: t("Find.ReplaceAll"), done: t("Web.Common.Done"),
    };
    for (const button of form.querySelectorAll("[data-find]")) {
      const label = labels[button.dataset.find];
      if (button.classList.contains("ds-button--icon")) {
        button.title = label;
        button.ariaLabel = label;
      } else {
        button.textContent = label;
      }
      button.addEventListener("click", () => this.findAction(button.dataset.find));
    }
    form.addEventListener("submit", (event) => {
      event.preventDefault();
      this.findAction("next");
    });
    const refresh = () => {
      clearTimeout(this.findTimer);
      this.findTimer = setTimeout(() => this.search(), 200);
    };
    this.findInput.addEventListener("input", refresh);
    for (const option of form.querySelectorAll("[data-find-option]")) option.addEventListener("change", refresh);
    form.addEventListener("keydown", (event) => {
      if (event.key === "Escape") this.findAction("done");
      if (event.key === "Enter" && event.target === this.findInput && event.shiftKey) {
        event.preventDefault();
        this.findAction("previous");
      }
    });
  }

  buildNotes() {
    this.notes.addEventListener("input", () => {
      clearTimeout(this.notesTimer);
      this.notesTimer = setTimeout(() => this.engine.call("setNotes", { slide: this.notesSlide, text: this.notes.value }), 400);
    });
    this.notes.addEventListener("blur", () => {
      if (!this.notesTimer) return;
      clearTimeout(this.notesTimer);
      this.notesTimer = null;
      this.engine.call("setNotes", { slide: this.notesSlide, text: this.notes.value });
    });
    // The divider drags to make the notes taller or shorter.
    const divider = this.root.querySelector(".app__notes-divider");
    const holder = this.root.querySelector(".app__notes");
    holder.style.height = `${Number(readSetting("notesHeight", "120"))}px`;
    divider.addEventListener("pointerdown", (event) => {
      event.preventDefault();
      const startY = event.clientY;
      const startHeight = holder.offsetHeight;
      const move = (moveEvent) => {
        const height = Math.min(Math.max(startHeight - (moveEvent.clientY - startY), 48), this.root.clientHeight * 0.6);
        holder.style.height = `${height}px`;
      };
      const up = () => {
        window.removeEventListener("pointermove", move);
        window.removeEventListener("pointerup", up);
        writeSetting("notesHeight", String(holder.offsetHeight));
      };
      window.addEventListener("pointermove", move);
      window.addEventListener("pointerup", up);
    });
  }

  // MARK: - Commands

  get hasDocument() {
    return Boolean(this.document);
  }

  get selection() {
    return this.engine.state?.sel ?? { shapes: [] };
  }

  get commands() {
    const state = this.engine.state;
    const info = this.engine.info;
    const has = this.hasDocument;
    const shapes = this.selection.shapes?.length ?? 0;
    const editingText = Boolean(this.canvas?.editing);
    const textual = has && (shapes > 0 || editingText);
    const look = this.look ?? {};
    const selected = shapes === 1 ? this.canvas?.shape(this.selection.shapes[0]) : null;
    // Master view edits the masters and layouts in the slides' place, so what is only a slide's is off.
    const master = Boolean(state?.masterView);
    const picked = master ? this.pickedSlides().map((id) => state.slides.find((slide) => slide.id === id)) : [];
    const layoutsPicked = picked.length > 0 && picked.every((slide) => slide?.role === "layout");
    return {
      new: { label: t("Menu.File.New"), shortcut: shortcut("N"), run: () => this.newDocument() },
      open: { label: t("Menu.File.Open"), shortcut: shortcut("O"), run: () => this.openPicked() },
      revert: {
        label: t("Menu.File.RevertToSaved"), enabled: Boolean(this.document?.handle) && (Boolean(state?.edited) || Boolean(this.document?.draftAt)),
        run: () => this.revertToSaved(),
      },
      duplicateDocument: { label: t("Menu.File.Duplicate"), enabled: has, run: () => this.duplicateDocument() },
      openPackage: { label: t("Web.Menu.OpenPackage"), run: () => this.openPicked({ package: true }) },
      close: { label: t("Menu.File.Close"), shortcut: shortcut("W"), enabled: has, run: () => this.closeDocument() },
      save: { label: t("Menu.File.Save"), shortcut: shortcut("S"), enabled: has, run: () => this.save() },
      saveAs: { label: t("Web.Menu.SaveAs"), shortcut: shortcut("S", { shift: true }), enabled: has, run: () => this.saveAs() },
      rename: { label: t("Menu.File.Rename"), enabled: has, run: () => this.renameDocument() },
      properties: { label: t("Mac.Menu.File.Properties"), enabled: has, run: () => this.showProperties() },
      exportPowerPoint: { label: t("Menu.File.Export.PowerPoint"), enabled: has, run: () => this.exportAs({ key: "pptx", extension: "pptx", mime: "application/vnd.openxmlformats-officedocument.presentationml.presentation" }) },
      share: { label: t("Toolbar.Share"), enabled: has && !master && !!navigator.share, run: () => this.sharePresentation() },
      keynoteCopy: { label: t("Export.Keynote"), enabled: has && !master, run: async () => {
        await this.flushEdits();
        const { result, payload } = await this.engine.call("save", { format: "key", keep: true });
        files.download(payload, result.fileName, result.mime);
      } },
      protectedCopy: { label: t("Protect.Copy"), enabled: has && !master, run: () => this.protectedCopy() },
      exportPDF: { label: t("Menu.File.Export.PDF"), enabled: has && !master, run: () => this.showExport("pdf") },
      exportImages: { label: t("Menu.File.Export.Images"), enabled: has && !master, run: () => this.showExport("images") },
      exportMovie: { label: t("Menu.File.Export.Movie"), enabled: has && !master && canMakeMovies, run: () => this.showExport("video") },
      print: { label: t("Menu.File.Print"), shortcut: shortcut("P"), enabled: has && !master, run: () => this.print() },
      undo: { label: t("Toolbar.Undo"), shortcut: shortcut("Z"), enabled: has && (state?.canUndo || editingText), run: () => this.undo() },
      redo: { label: t("Toolbar.Redo"), shortcut: shortcut("Z", { shift: true }), enabled: has && (state?.canRedo || editingText), run: () => this.redo() },
      cut: { label: t("Edit.Cut"), shortcut: shortcut("X"), enabled: has, run: () => this.clipboard("cut") },
      copy: { label: t("Edit.Copy"), shortcut: shortcut("C"), enabled: has, run: () => this.clipboard("copy") },
      paste: { label: t("Edit.Paste"), shortcut: shortcut("V"), enabled: has, run: () => this.clipboard("paste") },
      duplicate: { label: t("ActionBar.Duplicate"), shortcut: shortcut("D"), enabled: has && shapes > 0, run: () => this.engine.call("duplicate") },
      delete: { label: t("Menu.Edit.Delete"), enabled: has && shapes > 0, run: () => this.engine.call("delete") },
      selectAll: { label: t("Menu.Edit.SelectAll"), shortcut: shortcut("A"), enabled: has, run: () => this.selectAll() },
      deselectAll: { label: t("Menu.Edit.DeselectAll"), shortcut: shortcut("A", { shift: true }), enabled: has && shapes > 0, run: () => this.canvas.select([]) },
      find: { label: t("Menu.Edit.Find.Find"), shortcut: shortcut("F"), enabled: has, run: () => this.showFind(false) },
      findReplace: { label: t("Mac.Menu.Find.FindReplace"), shortcut: shortcut("F", { alt: true }), enabled: has, run: () => this.showFind(true) },
      findNext: { label: t("Menu.Edit.Find.Next"), shortcut: shortcut("G"), enabled: has, run: () => this.findAction("next") },
      findPrevious: { label: t("Menu.Edit.Find.Previous"), shortcut: shortcut("G", { shift: true }), enabled: has, run: () => this.findAction("previous") },
      newSlide: {
        label: master ? t("MasterView.NewLayout") : t("Slide.New"), shortcut: shortcut("N", { shift: true }), enabled: has,
        run: () => (master ? this.engine.call("addLayout") : this.engine.call("addSlide", { layout: this.currentLayout() })),
      },
      duplicateSlides: {
        label: master ? t("MasterView.Duplicate") : t("Slide.Menu.Duplicate"), enabled: has && (!master || layoutsPicked),
        run: () => this.engine.call("duplicateSlides", { ids: this.pickedSlides() }),
      },
      deleteSlides: {
        label: master ? t("MasterView.Delete") : t("Slide.Menu.Delete"),
        enabled: has && (master ? layoutsPicked && picked.length === 1 && picked[0].canDelete : (state?.slides.length ?? 0) > 1),
        run: () => this.engine.call("deleteSlides", { ids: this.pickedSlides() }),
      },
      renameLayout: { label: t("MasterView.Rename"), enabled: master && this.currentSlide()?.role === "layout", run: () => this.renameLayout(this.selection.slide) },
      masterView: {
        label: master ? t("MasterView.Close") : t("Toolbar.EditMasters"), enabled: has && (master || Boolean(info?.canEditMasters)),
        run: () => this.toggleMasterView(),
      },
      toggleHidden: { label: this.currentSlide()?.hidden ? t("Slide.Menu.Show") : t("Slide.Menu.Hide"), enabled: has && !master, run: () => this.engine.call("toggleHidden", { ids: this.pickedSlides() }) },
      moveSlideUp: { label: t("Slide.Menu.MoveUp"), enabled: has && !master && this.slideIndex() > 0, run: () => this.moveSlide(-1) },
      moveSlideDown: {
        label: t("Slide.Menu.MoveDown"), enabled: has && !master && this.slideIndex() >= 0 && this.slideIndex() < (state?.slides.length ?? 0) - 1,
        run: () => this.moveSlide(1),
      },
      previousSlide: { label: t("Menu.Slide.Previous"), shortcut: shortcut("↑", { alt: true }), enabled: has, run: () => this.stepSlide(-1) },
      nextSlide: { label: t("Menu.Slide.Next"), shortcut: shortcut("↓", { alt: true }), enabled: has, run: () => this.stepSlide(1) },
      headerFooter: { label: t("Mac.Menu.Slide.HeaderFooter"), enabled: has && !master, run: () => this.showHeaderFooter() },
      theme: { label: t("Mac.Menu.Format.Theme"), enabled: has && !master && this.engine.info?.canEditTheme !== false, run: () => this.showTheme() },
      viewModel: { label: t("Model.View"), enabled: has, run: () => this.viewModel() },
      workbook: { label: t("Workbook.Title"), enabled: has, run: () => this.editWorkbook() },
      diagram: { label: t("Insert.Diagram"), enabled: has, run: () => this.editDiagram() },
      equation: { label: t("Insert.Equation"), enabled: has, run: () => this.editEquation() },
      insertTextBox: { label: t("Menu.Insert.TextBox"), enabled: has, run: () => this.insert("insertTextBox") },
      insertTable: { label: t("Menu.Insert.Table"), enabled: has, run: () => this.insertTable() },
      insertPicture: { label: t("Menu.Insert.Choose"), shortcut: shortcut("I", { shift: true }), enabled: has, run: () => this.insertPicture() },
      draw: { label: t("ActionBar.Draw"), enabled: has, run: () => this.drawOnSlide() },
      narrate: { label: t("Record.Narration"), enabled: has, run: () => this.recordNarration() },
      insertAudio: { label: t("Insert.Audio"), enabled: has, run: async () => {
        const file = await files.pickFile({ audio: true });
        if (file) await this.insert("insertAudio", { ext: file.name.split(".").pop().toLowerCase() }, file.bytes);
      } },
      insertMovie: { label: t("Mac.Toolbar.Media"), enabled: has, run: () => this.insertMovie() },
      bold: { label: t("Format.Bold"), shortcut: shortcut("B"), enabled: textual, checked: look.bold, run: () => this.format({ bold: true }) },
      italic: { label: t("Format.Italic"), shortcut: shortcut("I"), enabled: textual, checked: look.italic, run: () => this.format({ italic: true }) },
      underline: { label: t("Format.Underline"), shortcut: shortcut("U"), enabled: textual, checked: look.underline, run: () => this.format({ underline: true }) },
      strike: { label: t("Format.Strikethrough"), enabled: textual, checked: look.strike, run: () => this.format({ strike: true }) },
      superscript: { label: t("Format.Superscript"), shortcut: shortcut("=", { control: true }), enabled: textual, checked: look.baseline > 0, run: () => this.format({ superscript: true }) },
      subscript: { label: t("Format.Subscript"), shortcut: shortcut("−", { control: true }), enabled: textual, checked: look.baseline < 0, run: () => this.format({ subscript: true }) },
      bigger: { label: t("Menu.Format.Bigger"), shortcut: shortcut("+"), enabled: textual, run: () => this.format({ sizeStep: 1 }) },
      smaller: { label: t("Menu.Format.Smaller"), shortcut: shortcut("-"), enabled: textual, run: () => this.format({ sizeStep: -1 }) },
      alignLeft: { label: t("Menu.Format.AlignLeft"), enabled: textual, checked: look.align === "l", run: () => this.format({ align: "l" }) },
      alignCenter: { label: t("Menu.Format.Centre"), shortcut: shortcut("|"), enabled: textual, checked: look.align === "ctr", run: () => this.format({ align: "ctr" }) },
      alignRight: { label: t("Menu.Format.AlignRight"), enabled: textual, checked: look.align === "r", run: () => this.format({ align: "r" }) },
      alignJustify: { label: t("Menu.Format.Justify"), enabled: textual, checked: look.align === "just", run: () => this.format({ align: "just" }) },
      bullets: { label: t("Format.List.Bullets"), enabled: textual, checked: look.list === "bullets", run: () => this.format({ list: look.list === "bullets" ? "none" : "bullets" }) },
      numbers: { label: t("Format.List.Numbers"), enabled: textual, checked: look.list === "numbers", run: () => this.format({ list: look.list === "numbers" ? "none" : "numbers" }) },
      indent: { label: t("Format.Indent"), shortcut: shortcut("]"), enabled: textual, run: () => this.format({ indent: 1 }) },
      outdent: { label: t("Format.Outdent"), shortcut: shortcut("["), enabled: textual, run: () => this.format({ indent: -1 }) },
      front: { label: t("Arrange.Front"), shortcut: shortcut("F", { shift: true, alt: false }), enabled: shapes > 0, run: () => this.engine.call("arrange", { how: "front" }) },
      forward: { label: t("Arrange.Forward"), shortcut: shortcut("F", { alt: true, shift: true }), enabled: shapes > 0, run: () => this.engine.call("arrange", { how: "forward" }) },
      backward: { label: t("Arrange.Backward"), shortcut: shortcut("B", { alt: true, shift: true }), enabled: shapes > 0, run: () => this.engine.call("arrange", { how: "backward" }) },
      back: { label: t("Arrange.Back"), shortcut: shortcut("B", { shift: true }), enabled: shapes > 0, run: () => this.engine.call("arrange", { how: "back" }) },
      group: { label: t("Arrange.Group"), shortcut: shortcut("G", { alt: true }), enabled: shapes > 1, run: () => this.engine.call("group") },
      ungroup: { label: t("Arrange.Ungroup"), shortcut: shortcut("G", { shift: true, alt: true }), enabled: selected?.kind === "group", run: () => this.engine.call("ungroup") },
      rotateLeft: { label: t("Arrange.RotateLeft"), enabled: shapes === 1, run: () => this.engine.call("rotate", { clockwise: false }) },
      rotateRight: { label: t("Arrange.RotateRight"), enabled: shapes === 1, run: () => this.engine.call("rotate", { clockwise: true }) },
      flipH: { label: t("Arrange.FlipHorizontal"), enabled: shapes === 1, run: () => this.engine.call("flip", { horizontally: true }) },
      flipV: { label: t("Arrange.FlipVertical"), enabled: shapes === 1, run: () => this.engine.call("flip", { horizontally: false }) },
      play: { label: t("Toolbar.PlayFromCurrent"), shortcut: shortcut("↩", { alt: true }), enabled: has && !master, run: () => this.play(this.selection.slide) },
      rehearse: { label: t("Play.Rehearse"), enabled: has && !master, run: () => this.play(null, { rehearse: true }) },
      playFromStart: { label: t("Toolbar.PlayFromStart"), shortcut: shortcut("↩", { alt: true, shift: true }), enabled: has && !master, run: () => this.play(this.engine.state?.slides[0]?.id) },
      playFromCurrent: { label: t("Toolbar.PlayFromCurrent"), enabled: has && !master, run: () => this.play(this.selection.slide) },
      playHere: { label: t("Web.Play.ThisWindow"), enabled: has && !master, run: () => this.play(this.selection.slide, { presenter: false }) },
      playPresenter: { label: t("Web.Play.PresenterView"), enabled: has && !master, run: () => this.play(this.selection.slide, { presenter: true }) },
      previewAnimations: { label: t("Menu.Play.PreviewAnimations"), enabled: has, run: () => this.previewAnimations() },
      customShows: { label: t("Menu.Play.CustomShows"), enabled: has, run: () => this.showCustomShows() },
      zoomIn: { label: t("Menu.View.ZoomIn"), shortcut: shortcut("="), enabled: has, run: () => this.stepZoom(1) },
      zoomOut: { label: t("Menu.View.ZoomOut"), shortcut: shortcut("-", { alt: true }), enabled: has, run: () => this.stepZoom(-1) },
      zoomToFit: { label: t("Menu.View.ZoomToFit"), shortcut: shortcut("9"), enabled: has, run: () => this.setZoom("fit") },
      actualSize: { label: t("Menu.View.ActualSize"), shortcut: shortcut("0"), enabled: has, run: () => this.setZoom(1) },
      toggleNavigator: { label: t("Menu.View.Navigator"), shortcut: shortcut("S", { control: true }), checked: !this.root.classList.contains("hides-navigator"), run: () => this.setPanelVisible("navigator", this.root.classList.contains("hides-navigator")) },
      toggleNotes: { label: t("Menu.View.Notes"), shortcut: shortcut("N", { alt: true }), checked: !this.root.classList.contains("hides-notes"), run: () => this.setPanelVisible("notes", this.root.classList.contains("hides-notes")) },
      toggleInspector: { label: t("Menu.View.Inspector"), shortcut: shortcut("I", { alt: true }), checked: !this.root.querySelector(".app__inspector").hidden, run: () => this.setPanelVisible("inspector", this.root.querySelector(".app__inspector").hidden) },
      fullScreen: {
        label: t("Web.Menu.FullScreen"),
        enabled: Boolean(document.fullscreenEnabled), checked: Boolean(document.fullscreenElement),
        run: () => (document.fullscreenElement ? document.exitFullscreen() : document.documentElement.requestFullscreen()),
      },
      chartData: { label: t("ActionBar.ChartData"), enabled: selected?.kind === "chart", run: () => this.showChartData() },
      crop: { label: t("Picture.Crop"), enabled: selected?.kind === "picture", run: () => this.crop() },
      resetCrop: { label: t("Picture.ResetCrop"), enabled: selected?.kind === "picture", run: () => this.engine.call("resetCrop") },
      replacePicture: { label: t("Picture.Replace"), enabled: selected?.kind === "picture", run: () => this.pickPicture((picture) => this.engine.call("replacePicture", picture.args, picture.bytes)) },
      fillPicture: { label: t("Fill.Picture.Choose"), enabled: shapes > 0, run: () => this.pickPicture((picture) => this.engine.call("setFillPicture", picture.args, picture.bytes)) },
      backgroundPicture: { label: t("Fill.Picture.Choose"), enabled: has, run: () => this.pickPicture((picture) => this.engine.call("setBackgroundPicture", picture.args, picture.bytes)) },
      about: { label: t("Menu.App.About", "Dazzle"), run: () => this.showAbout() },
      sourceCode: { label: t("Toolbar.SourceCode"), run: () => window.open(SOURCE_CODE_URL, "_blank", "noopener") },
      downloadApp: {
        label: t(appStorePlatform === "mac" ? "Web.Help.DownloadMacApp" : "Web.Help.DownloadiOSApp"),
        run: () => window.open(`${APP_STORE_URL}?platform=${appStorePlatform === "mac" ? "mac" : "iphone"}`, "_blank", "noopener"),
      },
      unsupported: {
        label: t("Toolbar.UnsupportedFeatures"),
        enabled: has && Boolean(info?.unsupported?.length || info?.omissions?.length || this.fontSubstitutions().length),
        run: () => this.showNotices({ always: true }),
      },
    };
  }

  run(id) {
    const command = this.commands[id];
    if (!command || command.enabled === false) return null;
    return Promise.resolve(command.run()).catch((error) => this.showMessage(error.message, "error"));
  }

  item(id) {
    const command = this.commands[id];
    return {
      label: command.label,
      shortcut: command.shortcut,
      checked: command.checked === undefined ? undefined : Boolean(command.checked),
      disabled: "enabled" in command && !command.enabled,
      action: () => this.run(id),
    };
  }

  items(...ids) {
    return ids.map((id) => (id === "-" ? { separator: true } : this.item(id)));
  }

  buildMenus() {
    const self = this;
    const menus = [
      { label: t("Menu.File"), get items() { return self.fileMenu(); } },
      { label: t("Menu.Edit"), get items() {
        return [
          ...self.items("undo", "redo", "-", "cut", "copy", "paste", "duplicate", "delete", "-", "selectAll", "deselectAll", "-"),
          { label: t("Menu.Edit.Find"), submenu: self.items("find", "findReplace", "findNext", "findPrevious") },
        ];
      } },
      { label: t("Menu.Insert"), get items() {
        const has = self.hasDocument;
        return [
          ...self.items("insertTextBox", "equation", "diagram", "workbook", "viewModel"),
          { label: t("Menu.Insert.Shape"), disabled: !has, submenu: self.shapeItems() },
          ...self.items("insertTable"),
          { label: t("Menu.Insert.Chart"), disabled: !has, submenu: self.chartItems() },
          { separator: true },
          ...self.items("insertPicture", "insertMovie", "insertAudio", "narrate", "draw"),
        ];
      } },
      { label: t("Menu.Slide"), get items() {
        return [
          ...self.items("newSlide"),
          { label: t("Menu.Slide.NewWithLayout"), disabled: !self.hasDocument, submenu: self.layoutItems() },
          ...self.items("duplicateSlides", "deleteSlides", "renameLayout", "toggleHidden", "-", "headerFooter", "-", "moveSlideUp", "moveSlideDown", "-", "previousSlide", "nextSlide"),
        ];
      } },
      { label: t("Menu.Format"), get items() {
        return [
          { label: t("Format.Section.Font"), submenu: self.items("bold", "italic", "underline", "strike", "-", "bigger", "smaller", "-", "superscript", "subscript") },
          { label: t("Format.Alignment"), submenu: self.items("alignLeft", "alignCenter", "alignRight", "alignJustify") },
          { label: t("Format.List"), submenu: self.items("bullets", "numbers", "-", "indent", "outdent") },
          { separator: true },
          ...self.items("theme"),
        ];
      } },
      { label: t("ActionBar.Arrange"), get items() {
        return [
          ...self.items("front", "forward", "backward", "back", "-"),
          { label: t("Menu.Arrange.AlignObjects"), disabled: !(self.selection.shapes?.length), submenu: [
            ["left", "Align.Left"], ["center", "Align.Center"], ["right", "Align.Right"], ["top", "Align.Top"], ["middle", "Align.Middle"], ["bottom", "Align.Bottom"],
          ].map(([how, key]) => ({ label: t(key), action: () => self.engine.call("align", { how }) })) },
          { label: t("Menu.Arrange.Distribute"), disabled: (self.selection.shapes?.length ?? 0) < 3, submenu: [
            { label: t("Align.DistributeHorizontally"), action: () => self.engine.call("distribute", { horizontally: true }) },
            { label: t("Align.DistributeVertically"), action: () => self.engine.call("distribute", { horizontally: false }) },
          ] },
          { separator: true },
          ...self.items("rotateLeft", "rotateRight", "flipH", "flipV", "-", "group", "ungroup"),
        ];
      } },
      { label: t("Menu.View"), get items() {
        const current = readSetting("appearance", "");
        const toolbar = self.root.querySelector("#toolbar");
        return [
          ...self.items("toggleNavigator", "toggleNotes", "toggleInspector", "-", "masterView", "-", "zoomIn", "zoomOut", "zoomToFit", "actualSize", "-"),
          { label: t("Web.Menu.Toolbar"), checked: !toolbar.hidden, action: () => {
            toolbar.hidden = !toolbar.hidden;
            writeSetting("toolbar", toolbar.hidden ? "0" : "1");
            self.toolbarOverflow.layout();
          } },
          { label: t("Web.Menu.CustomizeToolbar"), submenu: self.toolbarItems },
          { separator: true },
          { label: t("Web.Menu.Appearance"), submenu: [
            { label: t("Web.Appearance.System"), checked: current === "", action: () => self.applyAppearance("") },
            { label: t("Web.Appearance.Light"), checked: current === "light", action: () => self.applyAppearance("light") },
            { label: t("Web.Appearance.Dark"), checked: current === "dark", action: () => self.applyAppearance("dark") },
          ] },
          { separator: true },
          self.item("fullScreen"),
        ];
      } },
      { label: t("Menu.Play"), get items() {
        return [
          ...self.items("playFromStart", "playFromCurrent", "rehearse"),
          { label: t("Toolbar.PlayCustomShow"), disabled: !self.hasDocument, submenu: self.customShowItems() },
          ...self.items("customShows", "-", "playPresenter", "playHere", "-", "previewAnimations"),
        ];
      } },
      { label: t("Menu.Window"), get items() {
        return self.document ? [{ label: self.document.name, checked: true, action: () => self.canvas.element.focus() }] : [{ label: "Dazzle", disabled: true }];
      } },
      { label: t("Menu.Help"), get items() { return self.items(...(appStorePlatform ? ["downloadApp", "-"] : []), "sourceCode", "-", "about"); } },
    ];
    const bar = this.root.querySelector("#menu-bar");
    this.menuBarOverflow = attachMenuBar(bar, menus, { label: t("Web.Menu.Label"), overflowLabel: t("Toolbar.More") });
    const update = document.createElement("button");
    update.type = "button";
    update.className = "ds-button ds-button--ghost ds-button--xs app__update";
    update.innerHTML = `${icon("download")}<span></span>`;
    update.querySelector("span").textContent = t("Web.Update.Button");
    update.title = t("Web.Update.Available");
    update.hidden = true;
    bar.append(update);
    this.updateButton = update;
  }

  fileMenu() {
    const info = this.engine.info;
    const keynote = info?.saveFormats?.find((format) => format.key === "key");
    return [
      ...this.items("new", "open", ...(files.canPickPackages ? ["openPackage"] : [])),
      { label: t("Menu.File.OpenRecent"), submenu: this.recentItems() },
      { separator: true },
      ...this.items("close", "save", "saveAs", "duplicateDocument", "rename", "revert"),
      ...(navigator.share ? this.items("share") : []),
      { separator: true },
      { label: t("Menu.File.ExportTo"), disabled: !this.document, submenu: [
        this.item("exportPDF"), this.item("exportImages"), this.item("exportMovie"), this.item("exportPowerPoint"), this.item("keynoteCopy"), this.item("protectedCopy"),
        ...(keynote ? [{ label: t("Web.Export.Keynote"), action: () => this.exportAs(keynote) }] : []),
      ] },
      { separator: true },
      this.item("properties"),
      { separator: true },
      this.item("unsupported"),
      this.item("print"),
    ];
  }

  recentItems() {
    const recents = this.recents ?? [];
    if (!recents.length) return [{ label: t("Web.Start.NoRecent"), disabled: true }];
    return [
      ...recents.slice(0, 10).map((record) => ({ label: record.name, action: () => this.openRecord(record) })),
      { separator: true },
      { label: t("Menu.File.ClearRecent"), action: async () => {
        await storage.clearRecents();
        await this.refreshRecents();
      } },
    ];
  }

  /** The context menu over the slide, or over the selected shapes. */
  canvasMenu(shape) {
    if (!this.hasDocument) return null;
    if (!shape) {
      return [
        ...this.items("paste", "-", "selectAll", "-"),
        { label: t("Menu.Insert.Shape"), submenu: this.shapeItems() },
        ...this.items("insertTextBox", "insertPicture", "-", "newSlide"),
      ];
    }
    return [
      ...this.items("cut", "copy", "paste", "duplicate", "delete", "-", "front", "back", "-", "group", "ungroup"),
      ...(this.canvas.shape(shape)?.kind === "picture" ? [{ separator: true }, ...this.items("crop", "replacePicture")] : []),
      ...(this.canvas.shape(shape)?.kind === "chart" ? [{ separator: true }, this.item("chartData")] : []),
    ];
  }

  /** The context menu over slides in the navigator. */
  /** What can be done to a section, from its header's context menu. */
  sectionMenu(id) {
    if (!this.hasDocument) return null;
    const sections = this.engine.state.sections ?? [];
    const index = sections.findIndex((section) => section.id === id);
    if (index < 0) return null;
    return [
      { label: t("Section.Rename"), action: () => this.renameSection(id) },
      { separator: true },
      { label: t("Section.MoveUp"), disabled: index === 0, action: () => this.engine.call("moveSection", { id, to: index - 1 }) },
      { label: t("Section.MoveDown"), disabled: index === sections.length - 1, action: () => this.engine.call("moveSection", { id, to: index + 1 }) },
      { separator: true },
      { label: t("Section.Remove"), action: () => this.engine.call("removeSection", { id }) },
      { label: t("Section.RemoveAll"), action: () => this.engine.call("removeAllSections") },
    ];
  }

  /** Starts a section at a slide, then asks for its name. */
  async addSection(slide) {
    const response = await this.engine.call("addSection", { slide });
    if (response) await this.renameSection(response);
  }

  async renameSection(id) {
    const section = (this.engine.state.sections ?? []).find((each) => each.id === id);
    if (!section) return;
    const name = await this.askText(t("Section.Rename"), section.name, t("Section.Rename.Confirm"));
    if (name != null) await this.engine.call("renameSection", { id, name });
  }

  slideMenu(ids) {
    if (!this.hasDocument) return null;
    const hidden = ids.length && ids.every((id) => this.engine.state.slides.find((slide) => slide.id === id)?.hidden);
    // A master offers a new layout; a layout, what can be done to it.
    if (this.engine.state.masterView) {
      const isLayout = this.engine.state.slides.find((slide) => slide.id === ids[0])?.role === "layout";
      return [
        this.item("newSlide"),
        ...(isLayout ? [this.item("duplicateSlides"), { label: t("MasterView.Rename"), action: () => this.renameLayout(ids[0]) }, { separator: true }, this.item("deleteSlides")] : []),
        { separator: true },
        this.item("masterView"),
      ];
    }
    const sections = this.engine.state.sections ?? [];
    return [
      this.item("newSlide"),
      { label: t("Menu.Slide.NewWithLayout"), submenu: this.layoutItems() },
      { separator: true },
      { label: t("Edit.CutSlide"), action: () => this.copySlides(ids, { cut: true }) },
      { label: t("Edit.CopySlide"), action: () => this.copySlides(ids) },
      { label: t("Edit.PasteAfter"), action: () => this.clipboard("paste") },
      { separator: true },
      { label: t("Slide.Menu.Duplicate"), action: () => this.engine.call("duplicateSlides", { ids }) },
      { label: hidden ? t("Slide.Menu.Show") : t("Slide.Menu.Hide"), action: () => this.engine.call("toggleHidden", { ids }) },
      { label: t("Slide.Menu.Delete"), disabled: this.engine.state.slides.length <= ids.length, action: () => this.engine.call("deleteSlides", { ids }) },
      { separator: true },
      ...(ids.length === 1 && ids[0] === this.selection.slide ? [this.item("moveSlideUp"), this.item("moveSlideDown"), { separator: true }] : []),
      { label: t("Section.Add"), disabled: ids.length !== 1, action: () => this.addSection(ids[0]) },
      ...(sections.length > 1 ? [{
        label: t("Section.MoveSlideTo"),
        submenu: sections.map((section) => ({
          label: section.name || t("Section.Untitled"),
          disabled: ids.every((id) => section.slides.includes(id)),
          action: () => this.engine.call("moveSlidesToSection", { ids, section: section.id }),
        })),
      }] : []),
      { separator: true },
      { label: t("Slide.Menu.Play"), action: () => this.play(ids[0]) },
    ];
  }

  // MARK: - Editing

  currentSlide() {
    return this.engine.state?.slides.find((slide) => slide.id === this.selection.slide) ?? null;
  }

  /** Shows the masters and layouts in place of the slides, to be edited as slides are, or the slides again. */
  async toggleMasterView() {
    await this.canvas.endEditing();
    await this.flushNotes();
    await this.engine.call("masterView", { on: !this.engine.state?.masterView });
  }

  /** Asks for another name for a layout. */
  async renameLayout(id) {
    const layout = this.engine.state?.slides.find((slide) => slide.id === id);
    if (layout?.role !== "layout") return;
    const name = await this.askText(t("MasterView.Rename.Title"), layout.name, t("MasterView.Rename.Confirm"));
    if (name && name !== layout.name) await this.engine.call("renameLayout", { ids: [id], name });
  }

  currentLayout() {
    return this.engine.info?.outline?.find((slide) => slide.id === this.selection.slide)?.layout;
  }

  /** The slides the navigator has picked, or the current one. */
  pickedSlides() {
    const picked = [...(this.navigator?.selected ?? [])];
    return picked.length ? picked : [this.selection.slide].filter(Boolean);
  }

  /** Where the slide being edited is in the list, or -1. */
  slideIndex() {
    return (this.engine.state?.slides ?? []).findIndex((slide) => slide.id === this.selection.slide);
  }

  /** Slide › Move Slide Up and Down: the slide being edited, one place earlier or later, as on the Mac. */
  async moveSlide(step) {
    const index = this.slideIndex();
    const count = this.engine.state?.slides.length ?? 0;
    if (index < 0 || index + step < 0 || index + step >= count) return;
    await this.engine.call("moveSlides", { ids: [this.selection.slide], to: index + step });
  }

  async stepSlide(step) {
    const slides = this.engine.state?.slides ?? [];
    const index = slides.findIndex((slide) => slide.id === this.selection.slide);
    const next = slides[index + step];
    if (next) await this.pickSlide(next.id);
  }

  async pickSlide(id) {
    if (id === this.selection.slide) return;
    await this.canvas.endEditing();
    await this.flushNotes();
    await this.engine.call("select", { slide: id, shapes: [] });
  }

  async protectedCopy() {
    const record = this.document;
    const password = await this.requestPassword(true);
    if (!password || this.document !== record) return;
    try {
      await this.flushEdits();
      if (this.document !== record) return;
      const { result, payload } = await this.engine.call("protectedCopy", { password, author: readSetting("author", "") });
      files.download(payload, result.fileName.replace(/(\.[^.]+)$/, " - Copy$1"), result.mime);
    } catch (error) {
      this.showMessage(error.message, "error");
    }
  }

  requestPassword(protect = false) {
    return new Promise((resolve) => {
      const dialog = document.createElement("dialog");
      const form = document.createElement("form");
      form.method = "dialog";
      const field = document.createElement("input");
      field.type = "password";
      field.placeholder = t("Open.PasswordField");
      field.autocomplete = "off";
      const title = document.createElement("p");
      title.textContent = t(protect ? "Protect.Copy" : "Open.PasswordCopy");
      field.setAttribute("aria-label", field.placeholder);
      const confirmation = document.createElement("input");
      if (protect) {
        confirmation.type = "password";
        confirmation.placeholder = t("Protect.Confirm");
        confirmation.setAttribute("aria-label", confirmation.placeholder);
        field.autocomplete = confirmation.autocomplete = "new-password";
        field.maxLength = confirmation.maxLength = 255;
        field.required = confirmation.required = true;
        field.oninput = confirmation.oninput = () => {
          confirmation.setCustomValidity(field.value === confirmation.value ? "" : t("Protect.Mismatch"));
        };
      }
      const ok = document.createElement("button");
      ok.textContent = t("Common.OK");
      ok.value = "ok";
      const cancel = document.createElement("button");
      cancel.textContent = t("Common.Cancel");
      cancel.formNoValidate = true;
      form.append(title, field);
      if (protect) form.append(confirmation);
      form.append(ok, cancel);
      dialog.append(form);
      dialog.onclose = () => {
        resolve(dialog.returnValue === "ok" ? field.value : null);
        field.value = confirmation.value = "";
        dialog.remove();
      };
      document.body.append(dialog);
      dialog.showModal();
    });
  }

  async recordNarration() {
    const slide = this.engine.state.sel.slide;
    const record = this.document;
    const dialog = document.createElement("dialog");
    const title = document.createElement("h2");
    title.textContent = t("Record.Narration");
    const action = document.createElement("button");
    action.textContent = t("Record.Start");
    const cancel = document.createElement("button");
    cancel.textContent = t("Common.Cancel");
    const playback = document.createElement("audio");
    playback.controls = true;
    playback.hidden = true;
    const save = document.createElement("button");
    save.textContent = t("Common.OK");
    save.hidden = true;
    let recorder, stream, url, clip;
    const release = () => stream?.getTracks().forEach((track) => track.stop());
    const stop = () => {
      if (recorder?.state === "recording") recorder.stop();
      release();
    };
    const onHidden = () => { if (document.hidden) stop(); };
    document.addEventListener("visibilitychange", onHidden);
    dialog.onclose = () => {
      document.removeEventListener("visibilitychange", onHidden);
      stop();
      playback.pause();
      if (url) URL.revokeObjectURL(url);
      dialog.remove();
    };
    cancel.onclick = () => dialog.close();
    save.onclick = async () => {
      if (record !== this.document || slide !== this.engine.state.sel.slide || !clip) return;
      save.disabled = true;
      try {
        const { bytes, ext } = await narrationFile(clip);
        if (dialog.open && record === this.document && slide === this.engine.state.sel.slide) {
          await this.insert("insertAudio", { ext, narration: true }, bytes);
          dialog.close();
        }
      } catch (error) {
        this.showMessage(error.message, "error");
        save.disabled = false;
      }
    };
    action.onclick = async () => {
      if (recorder?.state === "recording") { stop(); return; }
      action.disabled = true;
      playback.pause();
      try {
        stream = await navigator.mediaDevices.getUserMedia({ audio: true });
        if (!dialog.open || document.hidden) { release(); return; }
        const chunks = [];
        recorder = new MediaRecorder(stream, MediaRecorder.isTypeSupported("audio/mp4") ? { mimeType: "audio/mp4" } : {});
        recorder.ondataavailable = (event) => { if (event.data.size) chunks.push(event.data); };
        recorder.onstop = () => {
          release();
          action.textContent = t("Record.Start");
          if (!dialog.open || !chunks.length) return;
          if (url) URL.revokeObjectURL(url);
          clip = new Blob(chunks, { type: recorder.mimeType });
          playback.src = url = URL.createObjectURL(clip);
          playback.hidden = save.hidden = false;
        };
        recorder.start();
        playback.hidden = save.hidden = true;
        action.textContent = t("Record.Stop");
      } catch {
        release();
        title.textContent = t("Record.Unavailable");
      } finally { action.disabled = false; }
    };
    dialog.append(title, playback, action, save, cancel);
    document.body.append(dialog);
    dialog.showModal();
  }

  async viewModel() {
    const first = await this.engine.call("viewModel");
    if (!first?.payload) return;
    const dialog = document.createElement("dialog");
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = first.result.size;
    canvas.style.cssText = "display:block;width:min(70vw,65vh,480px);touch-action:none;cursor:grab";
    const draw = ({ payload }) => canvas.getContext("2d").putImageData(new ImageData(new Uint8ClampedArray(payload), canvas.width), 0, 0);
    let textured = false;
    for (const id of first.result.images ?? []) {
      let bitmap;
      try {
        const source = await this.engine.call("modelImage", { id });
        bitmap = await createImageBitmap(new Blob([source.payload]), { imageOrientation: "none" });
        const scale = Math.min(1, 2048 / Math.max(bitmap.width, bitmap.height));
        const width = Math.max(1, Math.round(bitmap.width * scale)), height = Math.max(1, Math.round(bitmap.height * scale));
        const surface = document.createElement("canvas");
        surface.width = width;
        surface.height = height;
        const context = surface.getContext("2d");
        context.drawImage(bitmap, 0, 0, width, height);
        const pixels = context.getImageData(0, 0, width, height).data;
        const loaded = await this.engine.call("modelPixels", { id, width, height }, new Uint8Array(pixels.buffer));
        if (loaded) textured = true;
      } catch {
        // Leave unreadable materials in their base color.
      } finally { bitmap?.close(); }
    }
    draw(textured ? await this.engine.call("rotateModel") : first);
    let yaw = 0, pitch = 0, busy = false, changed = false, x, y;
    canvas.onpointerdown = (event) => {
      canvas.setPointerCapture(event.pointerId);
      x = event.clientX;
      y = event.clientY;
    };
    canvas.onpointermove = async (event) => {
      if (!canvas.hasPointerCapture(event.pointerId)) return;
      yaw += (event.clientX - x) / 100;
      pitch += (event.clientY - y) / 100;
      x = event.clientX;
      y = event.clientY;
      changed = true;
      if (busy) return;
      busy = true;
      try {
        while (changed && dialog.open) {
          changed = false;
          draw(await this.engine.call("rotateModel", { yaw, pitch }));
        }
      } finally { busy = false; }
    };
    const ok = document.createElement("button");
    ok.textContent = t("Common.OK");
    ok.onclick = () => dialog.close();
    dialog.append(canvas, ok);
    dialog.onclose = () => { dialog.remove(); this.engine.call("closeModel"); };
    document.body.append(dialog);
    dialog.showModal();
  }

  async workbookPreview(request) {
    const scene = await this.engine.call("workbookPreview", request);
    if (!scene) return;
    const media = new MediaStore({ call: (_, args) => this.engine.call("workbookMedia", args) });
    const holder = document.createElement("div");
    try {
      if (!(scene.w > 0 && scene.h > 0)) return;
      for (const path of sceneMedia(scene)) await media.url(path);
      holder.className = "app__export-stage";
      holder.append(new SlideDrawer(media).draw(scene));
      document.body.append(holder);
      await this.settleDrawing(holder);
      const width = Math.max(1, Math.round(1440 * scene.w / Math.max(scene.w, scene.h)));
      const rasteriser = new SlideRasteriser(media);
      return await encodeImage(await rasteriser.draw(holder.querySelector(".slide"), width), "png");
    } finally {
      holder.remove();
      media.clear();
      await this.engine.call("closeWorkbookPreview");
    }
  }

  async editWorkbook() {
    const book = await this.engine.call("workbook");
    if (!book) return;
    const dialog = document.createElement("dialog");
    const form = document.createElement("form");
    const changes = new Map();
    const list = document.createElement("div");
    list.style.cssText = "max-height:55vh;overflow:auto";
    const search = document.createElement("input");
    search.type = "search";
    search.placeholder = search.ariaLabel = t("Find.Placeholder");
    const controls = document.createElement("div");
    controls.style.cssText = "display:flex;align-items:center;gap:12px;justify-content:center";
    const status = document.createElement("span");
    status.setAttribute("aria-live", "polite");
    let start = 0, matches = book.cells;
    const page = (label, delta) => {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = t(label);
      button.onclick = () => { start += delta; render(); };
      return button;
    };
    const previous = page("Workbook.Previous", -50), next = page("Workbook.Next", 50);
    controls.append(previous, status, next);
    const render = () => {
      list.replaceChildren();
      list.scrollTop = 0;
      previous.disabled = start === 0;
      next.disabled = start + 50 >= matches.length;
      status.textContent = matches.length ? (start + 1) + "–" + Math.min(start + 50, matches.length) + " / " + matches.length : "0";
      for (const cell of matches.slice(start, start + 50)) {
        const row = document.createElement("label");
        row.style.cssText = "display:grid;grid-template-columns:1fr 2fr;gap:12px;align-items:center";
        const address = document.createElement("span");
        address.textContent = cell.sheet + "!" + cell.address;
        const result = document.createElement("small");
        result.style.display = "block";
        const showResult = () => { result.textContent = !cell.readOnly && !changes.has(cell.id) ? cell.cachedResult : ""; };
        showResult();
        address.append(result);
        row.append(address);
        const input = document.createElement("input");
        input.value = changes.get(cell.id)?.text ?? (cell.readOnly ? cell.displayValue : cell.value);
        input.readOnly = cell.readOnly;
        input.oninput = () => {
          if (input.value === cell.value) changes.delete(cell.id);
          else changes.set(cell.id, { id: cell.id, original: cell.value, text: input.value });
          showResult();
        };
        row.append(input);
        list.append(row);
      }
    };
    search.oninput = () => {
      const query = search.value.trim().toLocaleLowerCase();
      matches = book.cells.filter((cell) => [cell.sheet, cell.address, changes.get(cell.id)?.text ?? cell.displayValue ?? cell.value]
        .some((value) => value.toLocaleLowerCase().includes(query)));
      start = 0;
      render();
    };
    render();
    const title = document.createElement("h2");
    title.textContent = t("Workbook.Title");
    const ok = document.createElement("button");
    ok.textContent = t("Common.OK");
    const cancel = document.createElement("button");
    cancel.type = "button";
    cancel.textContent = t("Common.Cancel");
    cancel.onclick = () => dialog.close();
    form.append(title, search);
    if (book.cells.some((cell) => cell.acceptsFormula)) {
      const hint = document.createElement("small");
      hint.textContent = t("Workbook.FormulaHint");
      form.append(hint);
    }
    form.append(list, controls, ok, cancel);
    form.onsubmit = async (event) => {
      event.preventDefault();
      if (ok.disabled) return;
      if (!changes.size) { dialog.close(); return; }
      const request = { path: book.path, changes: Array.from(changes.values()) };
      ok.disabled = true;
      try {
        const preview = await this.workbookPreview(request).catch(() => undefined);
        if (!dialog.open) return;
        await this.engine.call("updateWorkbook", request, preview);
        dialog.close();
      } catch {
        this.showMessage(t("Workbook.Invalid"), "error");
      } finally { ok.disabled = false; }
    };
    dialog.append(form);
    dialog.onclose = () => dialog.remove();
    document.body.append(dialog);
    dialog.showModal();
  }

  async editDiagram() {
    const current = await this.engine.call("diagramOutline");
    const dialog = document.createElement("dialog");
    const form = document.createElement("form");
    form.method = "dialog";
    const layout = document.createElement("select");
    for (const { label, id } of current.layouts) layout.add(new Option(label, id));
    layout.value = current.layout;
    const help = document.createElement("p");
    help.textContent = t("Diagram.Help");
    const field = document.createElement("textarea");
    field.rows = 9;
    field.value = current.text;
    field.style.width = "100%";
    const ok = document.createElement("button");
    ok.textContent = t("Common.OK");
    ok.value = "ok";
    const cancel = document.createElement("button");
    cancel.textContent = t("Common.Cancel");
    const controls = document.createElement("div");
    controls.style.cssText = "display:flex;gap:6px;flex-wrap:wrap";
    let tracking = {};
    const request = () => ({ layout: layout.value, text: field.value, ...tracking });
    for (const [move, symbol, key] of [
      ["up", "↑", "CustomShow.MoveUp"], ["down", "↓", "CustomShow.MoveDown"],
      ["outdent", "⇤", "Format.Outdent"], ["indent", "⇥", "Format.Indent"],
    ]) {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = symbol;
      button.title = button.ariaLabel = t(key);
      button.onclick = async () => {
        const input = request();
        const result = await this.engine.call("moveDiagramItem", { previous: current.text, ...input, move, offset: field.selectionStart });
        if (!dialog.open || input.text !== field.value) return;
        if (result.text != null) {
          field.value = result.text;
          tracking = { previous: result.text, order: result.order };
          field.setSelectionRange(result.start, result.end);
        }
        field.focus();
      };
      controls.append(button);
    }
    form.append(layout, help, controls, field, ok, cancel);
    dialog.append(form);
    document.body.append(dialog);
    dialog.onclose = () => {
      if (dialog.returnValue === "ok" && field.value.trim()) this.engine.call("setDiagram", request());
      dialog.remove();
    };
    dialog.showModal();
    field.focus();
  }

  async editEquation() {
    const dialog = document.createElement("dialog");
    const field = document.createElement("input");
    field.placeholder = "a^2 + b^2 = c^2";
    field.value = (await this.engine.call("look"))?.equation ?? "";
    const preview = document.createElement("div");
    preview.style.cssText = "font-size:24px;min-height:88px;padding:16px";
    const form = document.createElement("form");
    form.method = "dialog";
    const ok = document.createElement("button");
    ok.textContent = t("Common.OK");
    ok.value = "ok";
    const cancel = document.createElement("button");
    cancel.textContent = t("Common.Cancel");
    const examples = document.createElement("div");
    examples.textContent = "sum(i=1,n,i^2)    int(0,1,x)    matrix(a,b;c,d)    root(3,x)    frac(x,y)    vec(v)";
    form.append(field, examples, preview, ok, cancel);
    dialog.append(form);
    document.body.append(dialog);
    field.oninput = async () => {
      const text = field.value;
      const result = await this.engine.call("equationPreview", { text });
      if (field.value === text) preview.innerHTML = result.math;
    };
    dialog.onclose = () => {
      dialog.remove();
      if (dialog.returnValue === "ok" && field.value.trim()) this.insert("equation", { text: field.value });
    };
    dialog.showModal();
    field.oninput();
  }

  async insert(command, args = {}, payload) {
    await this.canvas.endEditing();
    await this.engine.call(command, args, payload);
  }

  /** Sets character or paragraph formatting: on the text selected while typing, or all of the selected shapes' text. */
  async format(set) {
    if (!this.hasDocument) return;
    if (this.canvas.editing) {
      await this.canvas.sync();
      const range = this.canvas.textSelection();
      if (range) await this.engine.call("textSelection", range);
    }
    this.look = await this.engine.call("format", { set });
    this.updateLook();
  }

  async undo() {
    if (this.canvas.editing) {
      // Typing has its own undo until it is handed over.
      await this.canvas.endEditing();
    }
    await this.engine.call("undo");
  }

  async redo() {
    if (this.canvas.editing) await this.canvas.endEditing();
    await this.engine.call("redo");
  }

  async pasteHTML(html) {
    const template = document.createElement("template");
    template.innerHTML = html;
    const paragraphs = [];
    let paragraph;
    const context = document.createElement("canvas").getContext("2d");
    function read(node, attributes, lists) {
      if (node.nodeType === Node.TEXT_NODE) {
        const text = node.data.replace(/\s+/g, " ");
        if (!text.trim() && !paragraph) return;
        if (!paragraph) {
          paragraph = { runs: [], list: lists.at(-1), level: lists.length - 1 };
          paragraphs.push(paragraph);
        }
        paragraph.runs.push({ ...attributes, text });
        return;
      }
      if (node.nodeType !== Node.ELEMENT_NODE) return;
      const tag = node.localName;
      if (["style", "script", "noscript", "head", "template"].includes(tag)) return;
      if ((tag === "td" || tag === "th") && node.previousElementSibling) {
        if (!paragraph) {
          paragraph = { runs: [] };
          paragraphs.push(paragraph);
        }
        paragraph.runs.push({ text: "\t" });
      }
      const block = /^(p|div|li|h[1-6]|br|tr|blockquote)$/.test(tag);
      if (block) paragraph = null;
      if (tag === "ul" || tag === "ol") lists = [...lists, tag];
      const run = { ...attributes };
      const style = node.style;
      if (tag === "strong" || tag === "b" || /^h[1-6]$/.test(tag)) run.bold = true;
      if (style.fontWeight) run.bold = style.fontWeight === "bold" || Number(style.fontWeight) >= 600;
      if (["i", "em"].includes(tag) || style.fontStyle === "italic") run.italic = true;
      if (tag === "u" || style.textDecoration.includes("underline")) run.underline = true;
      if (tag === "a") run.link = node.getAttribute("href");
      if (style.fontFamily) run.font = style.fontFamily.split(",")[0].replace(/["']/g, "").trim();
      if (/^[\d.]+(px|pt)$/.test(style.fontSize)) run.size = parseFloat(style.fontSize) * (style.fontSize.endsWith("px") ? 0.75 : 1);
      if (style.color || node.getAttribute("color")) {
        context.fillStyle = style.color || node.getAttribute("color");
        if (context.fillStyle.startsWith("#")) run.color = context.fillStyle;
      }
      for (const child of node.childNodes) read(child, run, lists);
      if (block) paragraph = null;
    }
    for (const child of template.content.childNodes) read(child, {}, []);
    if (!paragraphs.length) return false;
    await this.insert("pasteRichText", { paragraphs });
    return true;
  }

  async writeClipboard(copied) {
    if (!copied) return;
    this.clipboardStamp = copied.text ?? "";
    this.localCopy = true;
    if (!navigator.clipboard?.writeText) return;
    try {
      await navigator.clipboard.writeText(this.clipboardStamp);
      this.localCopy = false;
    } catch {
      this.localCopy = true;
    }
  }

  async clipboard(action) {
    if (this.canvas.editing || document.activeElement?.matches?.("input, textarea")) {
      // Text being typed uses the browser's own clipboard.
      if (action === "paste") {
        const text = await navigator.clipboard?.readText?.().catch(() => null);
        if (text != null) document.execCommand("insertText", false, text);
        else this.showMessage(t("Web.Clipboard.PasteShortcut", shortcut("V")), "info");
      } else {
        document.execCommand(action);
      }
      return;
    }
    if (action === "copy" || action === "cut") {
      const slides = document.activeElement?.closest?.(".app__navigator") ? this.pickedSlides() : null;
      const copied = await this.engine.call("copy", slides ? { slides } : {});
      await this.writeClipboard(copied);
      if (action === "cut") {
        if (copied?.kind === "slides") await this.engine.call("deleteSlides", { ids: slides ?? [this.selection.slide] });
        else await this.engine.call("delete");
      }
      return;
    }
    if (this.localCopy && await this.engine.call("hasClipboard")) return this.engine.call("paste");
    const items = await navigator.clipboard?.read?.().catch(() => null);
    const image = items?.flatMap((item) => item.types.filter((type) => type.startsWith("image/")).map((type) => [item, type]))[0];
    if (image) {
      const blob = await image[0].getType(image[1]);
      await this.insertPictureBytes(new Uint8Array(await blob.arrayBuffer()));
      return;
    }
    const formatted = items?.find((item) => item.types.includes("text/html"));
    if (formatted && await this.pasteHTML(await (await formatted.getType("text/html")).text())) return;
    const text = await navigator.clipboard?.readText?.().catch(() => null);
    const hasOwn = await this.engine.call("hasClipboard");
    if (hasOwn && (text == null || text === this.clipboardStamp)) {
      await this.engine.call("paste");
      return;
    }
    if (text) await this.engine.call("pasteText", { text });
    else if (hasOwn) await this.engine.call("paste");
  }

  async copySlides(ids, { cut = false } = {}) {
    const copied = await this.engine.call("copy", { slides: ids });
    await this.writeClipboard(copied);
    if (cut && this.engine.state.slides.length > ids.length) await this.engine.call("deleteSlides", { ids });
  }

  async selectAll() {
    if (this.canvas.editing) {
      document.getSelection().selectAllChildren(this.canvas.editing.flow);
      return;
    }
    await this.engine.call("selectAll");
  }

  /** Opens the table size picker under the toolbar's table button, or closes it when it is open. */
  insertTable() {
    if (closeTablePicker()) return;
    const toolbar = this.root.querySelector("#toolbar");
    const button = toolbar.querySelector('[data-command="insertTable"]');
    const anchor = button.getClientRects().length ? button : toolbar.hidden ? this.root.querySelector("#menu-bar") : toolbar;
    openTablePicker(this.root, anchor, { icon, onInsert: (size) => this.insert("insertTable", size) });
  }

  async pickPicture(use) {
    const file = await files.pickFile({ pictures: true }).catch(() => null);
    if (!file) return;
    const picture = await preparePicture(file.bytes, file.name);
    if (!picture) {
      this.showMessage(t("Error.UnreadablePicture"), "error");
      return;
    }
    await use({ args: { ext: picture.ext, w: picture.w, h: picture.h, tiled: false }, bytes: picture.bytes });
  }

  async insertPicture() {
    const file = await files.pickFile({ pictures: true }).catch(() => null);
    if (file) await this.insertPictureBytes(file.bytes, file.name);
  }

  async insertPictureBytes(bytes, name = "", frame = null, at = null) {
    const picture = await preparePicture(bytes, name);
    if (!picture) {
      this.showMessage(t("Error.UnreadablePicture"), "error");
      return;
    }
    await this.insert("insertPicture", { ext: picture.ext, w: picture.w, h: picture.h, ...(frame ? { frame } : {}), ...(at ? { at } : {}) }, picture.bytes);
  }

  async drawOnSlide() {
    await this.canvas.endEditing();
    const size = this.engine.info.size;
    const sheet = this.sheet(`
      <form class="ds-sheet" style="width:min(90vw,960px);max-width:95vw" role="dialog" aria-label="${escapeHTML(t("ActionBar.Draw"))}">
        <div class="ds-sheet__body">
          <canvas style="width:100%;max-height:65vh;background:white;touch-action:none;cursor:crosshair"></canvas>
          <input type="color" value="#1469cc" aria-label="${escapeHTML(t("Mac.Inspector.Colour"))}">
          <label>${escapeHTML(t("Draw.Width"))}<input type="range" min="1" max="24" value="4"></label>
        </div>
        <div class="ds-sheet__buttons">
          <button type="button" class="ds-button" data-cancel>${escapeHTML(t("Web.Common.Cancel"))}</button>
          <button type="submit" disabled class="ds-button ds-button--primary">${escapeHTML(t("Common.Done"))}</button>
        </div>
      </form>`);
    const canvas = sheet.querySelector("canvas");
    const scale = Math.min(2, 4096 / Math.max(size.w, size.h));
    canvas.width = Math.ceil(size.w * scale);
    canvas.height = Math.ceil(size.h * scale);
    const ctx = canvas.getContext("2d");
    ctx.scale(scale, scale);
    ctx.lineCap = ctx.lineJoin = "round";
    let left = size.w, top = size.h, right = 0, bottom = 0;
    function draw(event) {
      if (!canvas.hasPointerCapture(event.pointerId)) return;
      const rect = canvas.getBoundingClientRect();
      const x = (event.clientX - rect.left) / rect.width * size.w;
      const y = (event.clientY - rect.top) / rect.height * size.h;
      const pad = ctx.lineWidth;
      left = Math.max(0, Math.min(left, x - pad));
      top = Math.max(0, Math.min(top, y - pad));
      right = Math.min(size.w, Math.max(right, x + pad));
      bottom = Math.min(size.h, Math.max(bottom, y + pad));
      if (event.type === "pointerdown") ctx.moveTo(x, y);
      ctx.lineTo(x, y);
      ctx.stroke();
      ctx.beginPath();
      ctx.moveTo(x, y);
      sheet.querySelector("[type=submit]").disabled = false;
    }
    canvas.onpointerdown = (event) => {
      canvas.setPointerCapture(event.pointerId);
      ctx.strokeStyle = sheet.querySelector("[type=color]").value;
      ctx.lineWidth = Number(sheet.querySelector("[type=range]").value);
      ctx.beginPath();
      draw(event);
    };
    canvas.onpointermove = draw;
    sheet.querySelector("form").onsubmit = async (event) => {
      event.preventDefault();
      const crop = document.createElement("canvas");
      crop.width = Math.ceil((right - left) * scale);
      crop.height = Math.ceil((bottom - top) * scale);
      crop.getContext("2d").drawImage(canvas, -left * scale, -top * scale);
      const blob = await new Promise((resolve) => crop.toBlob(resolve));
      dismissSheet(sheet);
      if (blob) await this.insertPictureBytes(new Uint8Array(await blob.arrayBuffer()), "Drawing.png",
        { x: left, y: top, w: right - left, h: bottom - top });
    };
  }

  async insertMovie() {
    const file = await files.pickFile({ movies: true }).catch(() => null);
    if (file) await this.insertMovieBytes(file.bytes, file.name);
  }

  async insertMovieBytes(bytes, name, at = null) {
    const ext = (name.split(".").pop() ?? "mp4").toLowerCase();
    const type = { mov: "video/quicktime", webm: "video/webm", m4v: "video/x-m4v" }[ext] ?? "video/mp4";
    const movie = await prepareMovie(bytes, type);
    if (!movie) {
      this.showMessage(t("Error.UnreadableVideo"), "error");
      return;
    }
    // The poster's PNG, then the movie, in one payload.
    const payload = new Uint8Array(movie.poster.length + bytes.length);
    payload.set(movie.poster, 0);
    payload.set(bytes, movie.poster.length);
    await this.insert("insertVideo", { posterLength: movie.poster.length, w: movie.w * 0.75, h: movie.h * 0.75, ext: ext === "m4v" ? "mp4" : ext, ...(at ? { at } : {}) }, payload);
  }

  /**
   * A file dropped on the window: a presentation opens, a picture or movie goes on the slide,
   * centred where it was let go when that was on the slide.
   */
  async dropped(file, where = null) {
    let at = null;
    const scene = this.canvas.scene;
    if (where && scene && this.canvas.element.contains(where.target)) {
      const point = this.canvas.point(where);
      if (point.x >= 0 && point.y >= 0 && point.x <= scene.w && point.y <= scene.h) at = point;
    }
    if (/\.(pptx|pptm|ppsx|key)$/i.test(file.name) || !this.hasDocument) {
      await this.openFile(file);
    } else if (/\.(mp4|m4v|mov|webm)$/i.test(file.name)) {
      await this.insertMovieBytes(file.bytes, file.name, at);
    } else {
      await this.insertPictureBytes(file.bytes, file.name, null, at);
    }
  }

  print() {
    // Each slide prints on a page of its own, as the slides are drawn for the slideshow.
    this.preparePrint().then(() => window.print());
  }

  /**
   * Lays the slides out for printing: a page each at the slide's size, or as
   * notes pages or handouts on paper (`layout`), as the Mac's PDF export does.
   */
  async preparePrint({ layout = "slides", slides = null } = {}) {
    document.querySelector(".app__print")?.remove();
    const holder = document.createElement("div");
    holder.className = "app__print";
    const drawer = new SlideDrawer(this.media);
    const size = this.engine.info.size;
    const chosen = slides ?? (this.engine.state.slides.filter((slide) => !slide.hidden).map((slide) => slide.id));
    const entries = [];
    for (const id of chosen) {
      const scene = await this.engine.call("scene", { slide: id });
      for (const path of sceneMedia(scene)) await this.media.url(path);
      const notes = layout === "notes" ? (await this.engine.call("timeline", { slide: id })).notes : "";
      entries.push({ scene, notes });
    }
    const { size: pageSize, pages } = layoutPages({
      slides: entries, size, layout,
      place: (page, index, rect) => {
        const drawn = drawer.draw(entries[index].scene);
        // Slides are drawn a pixel to a point; pages are measured in points, 4/3 of a pixel.
        Object.assign(drawn.style, { position: "absolute", left: `${rect.x}pt`, top: `${rect.y}pt`, transform: `scale(${(rect.w / size.w) * (4 / 3)})` });
        page.append(drawn);
      },
    });
    const style = document.createElement("style");
    style.textContent = `@page { size: ${pageSize.w}pt ${pageSize.h}pt; margin: 0; }`;
    holder.append(style, ...pages);
    // Laid out off screen, so text can be measured and fitted before the browser prints it.
    document.body.append(holder);
    await this.settleDrawing(holder);
    window.addEventListener("afterprint", () => holder.remove(), { once: true });
  }

  /** Waits for the pictures and fonts slides under `holder` use, then fits their text. */
  async settleDrawing(holder) {
    await Promise.all([...this.media.pending.values()]);
    await document.fonts.ready;
    await new Promise((resolve) => requestAnimationFrame(resolve));
    const drawer = new SlideDrawer(this.media);
    for (const slide of holder.querySelectorAll(".slide")) drawer.fit(slide);
  }

  // MARK: - Exporting

  /** The slides an export takes: the current one, or all, with or without hidden ones. */
  exportedSlides(options) {
    const slides = this.engine.state.slides;
    if (options.scope === "chosen") {
      const ids = new Set(this.navigator?.selected ?? []);
      if (!ids.size) ids.add(this.selection.slide);
      return slides.filter((slide) => ids.has(slide.id)).map((slide) => slide.id);
    }
    if (options.scope === "current") return slides.filter((slide) => slide.id === this.selection.slide).map((slide) => slide.id);
    const shown = slides.filter((slide) => options.hidden || !slide.hidden);
    return (shown.length ? shown : slides).map((slide) => slide.id);
  }

  /** The presentation's name without its extension, for the files an export makes. */
  exportName() {
    return (this.document?.name ?? "Presentation").replace(/\.[^.]+$/, "").replace(/[/:\\?%*|"<>]/g, "-").trim() || "Presentation";
  }

  /** Export as PDF, Images or Movie: what to export and how, as the options under the Mac's save panel. */
  showExport(format) {
    if (!this.hasDocument) return;
    const options = { scope: "all", hidden: false, layout: "slides", image: "png", width: 1920, seconds: 5, useTimings: true, ...this.exportOptions };
    const size = this.engine.info.size;
    const resolution = (width) => `${width} × ${Math.round(width / (size.w / size.h))}`;
    const row = (label, control) => `<span class="ds-form__label">${escapeHTML(label)}</span><span class="ds-form__control">${control}</span>`;
    const popup = (name, label, entries, value) => `<span class="ds-popup ds-popup--xs"><select class="ds-popup__select" name="${name}" aria-label="${escapeHTML(label)}">${
      entries.map(([key, text]) => `<option value="${escapeHTML(String(key))}"${String(key) === String(value) ? " selected" : ""}>${escapeHTML(text)}</option>`).join("")
    }</select>${icon("chevronDown", "ds-popup__chevron")}</span>`;
    const title = { pdf: "Menu.File.Export.PDF", images: "Menu.File.Export.Images", video: "Menu.File.Export.Movie" }[format];
    const backdrop = this.sheet(`
      <form class="ds-sheet" role="dialog" aria-labelledby="export-title">
        <div class="ds-sheet__body">
          <h2 class="ds-sheet__title" id="export-title">${escapeHTML(t(title).replace("…", ""))}</h2>
          <div class="ds-form">
            ${row(t("Export.Scope"), popup("scope", t("Export.Scope"), [["all", t("Export.Scope.All")], ["current", t("Export.Scope.Current")], ["chosen", t("Export.Scope.Selected")]], options.scope))}
            ${row("", `<label class="ds-check"><input type="checkbox" name="hidden"${options.hidden ? " checked" : ""}${options.scope !== "all" ? " disabled" : ""}>${escapeHTML(t("Export.IncludeHidden"))}</label>`)}
            ${format === "pdf" ? row(t("Export.Layout"), popup("layout", t("Export.Layout"), PAGE_LAYOUTS.map(([key, label]) => [key, t(label)]), options.layout)) : ""}
            ${format === "images" ? row(t("Export.ImageFormat"), popup("image", t("Export.ImageFormat"), [["png", "PNG"], ["jpeg", "JPEG"]], options.image)) : ""}
            ${format !== "pdf" ? row(t("Export.Resolution"), popup("width", t("Export.Resolution"), RESOLUTIONS.map((width) => [width, resolution(width)]), options.width)) : ""}
            ${format === "video" ? row("", `<label class="ds-check"><input type="checkbox" name="useTimings"${options.useTimings ? " checked" : ""}>${escapeHTML(t("Show.UseTimings"))}</label>`) : ""}
            ${format === "video" ? row(t("Export.SecondsPerSlide"), `<span class="ds-stepper ds-stepper--xs"><input class="ds-stepper__input ds-numeric" type="number" name="seconds" min="1" max="60" step="1" value="${options.seconds}" aria-label="${escapeHTML(t("Export.SecondsPerSlide"))}"></span><span class="ds-caption">${escapeHTML(t("Export.Seconds", "").trim())}</span>`) : ""}
          </div>
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Web.Common.Cancel"))}</button>
          <button class="ds-button ds-button--primary" type="submit">${escapeHTML(t("Export.Share"))}</button>
        </div>
      </form>`);
    const form = backdrop.querySelector("form");
    form.elements.scope.addEventListener("change", () => { form.elements.hidden.disabled = form.elements.scope.value !== "all"; });
    form.addEventListener("submit", (event) => {
      event.preventDefault();
      const data = new FormData(form);
      Object.assign(options, {
        scope: data.get("scope"), hidden: data.get("hidden") === "on",
        ...(format === "pdf" ? { layout: data.get("layout") } : {}),
        ...(format === "images" ? { image: data.get("image") } : {}),
        ...(format !== "pdf" ? { width: Number(data.get("width")) } : {}),
        ...(format === "video" ? { useTimings: data.has("useTimings"), seconds: Math.min(Math.max(Number(data.get("seconds")) || 5, 1), 60) } : {}),
      });
      this.exportOptions = options;
      dismissSheet(backdrop);
      // Asking where to save comes first, while this click still lets the page ask.
      if (format === "pdf") this.exportPDF(options);
      else if (format === "images") this.exportImages(options);
      else this.exportMovie(options);
    });
  }

  async exportPDF(options) {
    await this.flushEdits();
    await this.preparePrint({ layout: options.layout, slides: this.exportedSlides(options) });
    window.print();
  }

  /** Draws a slide off screen, laid out and fitted, ready to be drawn as a picture. */
  async drawOffscreen(id) {
    const scene = await this.engine.call("scene", { slide: id });
    for (const path of sceneMedia(scene)) await this.media.url(path);
    const holder = document.createElement("div");
    holder.className = "app__export-stage";
    holder.append(new SlideDrawer(this.media).draw(scene));
    document.body.append(holder);
    await this.settleDrawing(holder);
    return holder;
  }

  /** A slide as a canvas `width` pixels wide. */
  async slidePicture(rasteriser, id, width, opaque = true) {
    const holder = await this.drawOffscreen(id);
    try {
      return await rasteriser.draw(holder.querySelector(".slide"), width, { opaque });
    } finally {
      holder.remove();
    }
  }

  /** One picture per slide, numbered after the presentation, into a folder the user picks or a zip. */
  async exportImages(options) {
    const folder = files.canPickFolders ? await files.pickFolder().catch((error) => {
      this.showMessage(error.message, "error");
      return null;
    }) : undefined;
    if (folder === null) return;
    await this.flushEdits();
    const ids = this.exportedSlides(options);
    const all = this.engine.state.slides.map((slide) => slide.id);
    const extension = options.image === "jpeg" ? "jpg" : "png";
    const base = this.exportName();
    const rasteriser = new SlideRasteriser(this.media, this.fontFiles ?? []);
    const made = [];
    let failed = false;
    for (const id of ids) {
      const name = `${base} ${String(all.indexOf(id) + 1).padStart(3, "0")}.${extension}`;
      try {
        const bytes = await encodeImage(await this.slidePicture(rasteriser, id, options.width), options.image);
        if (folder) await files.writeIntoFolder(folder, name, bytes);
        else made.push({ name, bytes });
      } catch {
        failed = true;
      }
    }
    if (!folder && made.length) {
      if (made.length === 1) files.download(made[0].bytes, made[0].name, options.image === "jpeg" ? "image/jpeg" : "image/png");
      else files.download(zip(made), `${base}.zip`, "application/zip");
    }
    if (failed) this.showMessage(t("Mac.Export.Images.Failed"), "error");
  }

  /** A movie of the slides, each held for its own time or the seconds asked for, with a sheet showing how far it has got. */
  async exportMovie(options) {
    const name = `${this.exportName()}.mp4`;
    const kind = { mime: "video/mp4", extension: "mp4", description: t("Export.Format.Video") };
    let handle;
    try {
      handle = await files.pickSaveHandle(name, kind);
    } catch (error) {
      this.showMessage(error.message, "error");
      return;
    }
    if (handle === null) return;
    await this.flushEdits();
    const ids = this.exportedSlides(options);
    // Slides that move on by themselves keep their own time.
    const durations = [];
    for (const id of ids) durations.push(options.useTimings ? (await this.engine.call("timeline", { slide: id })).after ?? options.seconds : options.seconds);
    const size = this.engine.info.size;
    const width = options.width;
    const height = Math.round(width / (size.w / size.h));
    let cancelled = false;
    const backdrop = this.sheet(`
      <div class="ds-sheet" role="dialog" aria-labelledby="movie-title">
        <div class="ds-sheet__body app__update-body">
          <h2 class="ds-sheet__title" id="movie-title">${escapeHTML(t("Mac.Export.Movie.Progress"))}</h2>
          <div class="ds-progress" role="progressbar" aria-labelledby="movie-title" aria-valuemin="0" aria-valuemax="100" aria-valuenow="0"><div class="ds-progress__bar"></div></div>
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Web.Common.Cancel"))}</button>
        </div>
      </div>`);
    // Cancel and Escape both close the sheet, and both stop the movie.
    backdrop.querySelector("[data-cancel]").addEventListener("click", () => { cancelled = true; });
    backdrop.addEventListener("keydown", (event) => { if (event.key === "Escape") cancelled = true; });
    const bar = backdrop.querySelector(".ds-progress");
    const rasteriser = new SlideRasteriser(this.media, this.fontFiles ?? []);
    try {
      const movie = await makeMovie({
        count: ids.length, durations, width, height,
        picture: (index) => this.slidePicture(rasteriser, ids[index], width),
        progress: (fraction) => {
          bar.setAttribute("aria-valuenow", String(Math.round(fraction * 100)));
          bar.style.setProperty("--ds-progress", `${fraction * 100}%`);
        },
        cancelled: () => cancelled,
      });
      if (movie) {
        if (handle) await files.writeHandle(handle, movie);
        else files.download(movie, name, kind.mime);
        return;
      }
      // Cancelled: the empty file the save panel made goes too.
      await handle?.remove?.().catch(() => {});
    } catch {
      await handle?.remove?.().catch(() => {});
      if (!cancelled) this.showMessage(t("Error.VideoExport"), "error");
    } finally {
      dismissSheet(backdrop);
    }
  }

  /** Plays the slide's animations through on the canvas, one step after another. */
  async previewAnimations() {
    const slide = this.selection.slide;
    const timeline = await this.engine.call("timeline", { slide });
    if (!timeline.steps || timeline.through < 0) return;
    await this.canvas.endEditing();
    const started = performance.now();
    const element = this.canvas.slide;
    const tick = async () => {
      const elapsed = (performance.now() - started) / 1000;
      if (elapsed > timeline.through + 0.6 || this.canvas.slide !== element) {
        applyFrame(element, null);
        return;
      }
      const frame = await this.engine.call("frame", { slide, elapsed, through: true });
      applyFrame(element, frame);
      requestAnimationFrame(tick);
    };
    requestAnimationFrame(tick);
  }

  async play(slideID, options = {}) {
    if (!this.hasDocument) return;
    await this.canvas.endEditing();
    await this.flushNotes();
    const presenter = options.presenter ?? hasSecondDisplay();
    await this.slideshow.start(slideID ?? this.engine.state.slides[0]?.id, { presenter, customShow: options.customShow, rehearse: options.rehearse });
    if (presenter && this.slideshow.mode !== "presenter") this.showMessage(t("Web.Play.PopupBlocked"), "info");
  }

  stepZoom(direction) {
    const current = this.canvas.scale;
    const next = direction > 0 ? ZOOMS.find((z) => z > current + 0.001) : [...ZOOMS].reverse().find((z) => z < current - 0.001);
    if (next) this.setZoom(next);
  }

  setZoom(zoom) {
    this.canvas.setZoom(zoom);
    this.zoomSelect.value = String(zoom);
  }

  // MARK: - Pictures and charts

  /** Crops the picture: dragging the visible part's edges over the whole image, in a sheet. */
  async crop() {
    const data = await this.engine.call("inspect");
    const shape = data?.shape;
    if (!shape?.image) return;
    const src = this.canvas.slide?.querySelector(`.shape[data-id="${shape.id}"] image`)?.getAttribute("href");
    if (!src) return;
    const image = shape.image;
    const scale = Math.min(480 / image.w, 320 / image.h);
    const backdrop = this.sheet(`
      <form class="ds-sheet app__crop-sheet" role="dialog" aria-labelledby="crop-title">
        <div class="ds-sheet__body">
          <h2 class="ds-sheet__title" id="crop-title">${escapeHTML(t("Picture.Crop"))}</h2>
          <div class="app__crop" style="width:${image.w * scale}px;height:${image.h * scale}px">
            <img src="${src}" alt="" draggable="false" width="${Math.round(image.w * scale)}" height="${Math.round(image.h * scale)}">
            <div class="app__crop-frame">${["nw", "n", "ne", "e", "se", "s", "sw", "w"].map((h) => `<span class="canvas__handle canvas__handle--${h}" data-handle="${h}"></span>`).join("")}</div>
          </div>
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Web.Common.Cancel"))}</button>
          <button class="ds-button ds-button--primary" type="submit">${escapeHTML(t("Picture.DoneCropping"))}</button>
        </div>
      </form>`);
    const frame = backdrop.querySelector(".app__crop-frame");
    // The visible part, in the image's own fractions.
    let crop = { l: (shape.x - image.x) / image.w, t: (shape.y - image.y) / image.h, r: (image.x + image.w - shape.x - shape.w) / image.w, b: (image.y + image.h - shape.y - shape.h) / image.h };
    const place = () => Object.assign(frame.style, {
      left: `${crop.l * 100}%`, top: `${crop.t * 100}%`, right: `${crop.r * 100}%`, bottom: `${crop.b * 100}%`,
    });
    place();
    frame.addEventListener("pointerdown", (event) => {
      event.preventDefault();
      const handle = event.target.dataset.handle ?? "move";
      const start = { x: event.clientX, y: event.clientY, crop: { ...crop } };
      const width = image.w * scale;
      const height = image.h * scale;
      const move = (moveEvent) => {
        const dx = (moveEvent.clientX - start.x) / width;
        const dy = (moveEvent.clientY - start.y) / height;
        const next = { ...start.crop };
        if (handle === "move") {
          const w = 1 - next.l - next.r;
          const h = 1 - next.t - next.b;
          next.l = Math.min(Math.max(next.l + dx, 0), 1 - w);
          next.t = Math.min(Math.max(next.t + dy, 0), 1 - h);
          next.r = 1 - w - next.l;
          next.b = 1 - h - next.t;
        } else {
          if (handle.includes("w")) next.l = Math.min(Math.max(next.l + dx, 0), 1 - next.r - 0.02);
          if (handle.includes("e")) next.r = Math.min(Math.max(next.r - dx, 0), 1 - next.l - 0.02);
          if (handle.includes("n")) next.t = Math.min(Math.max(next.t + dy, 0), 1 - next.b - 0.02);
          if (handle.includes("s")) next.b = Math.min(Math.max(next.b - dy, 0), 1 - next.t - 0.02);
        }
        crop = next;
        place();
      };
      const up = () => {
        window.removeEventListener("pointermove", move);
        window.removeEventListener("pointerup", up);
      };
      window.addEventListener("pointermove", move);
      window.addEventListener("pointerup", up);
    });
    backdrop.querySelector("form").addEventListener("submit", async (event) => {
      event.preventDefault();
      dismissSheet(backdrop);
      const frameRect = {
        x: image.x + crop.l * image.w, y: image.y + crop.t * image.h,
        w: image.w * (1 - crop.l - crop.r), h: image.h * (1 - crop.t - crop.b),
      };
      await this.engine.call("setCrop", { shape: shape.id, crop: [crop.l, crop.t, crop.r, crop.b], frame: frameRect });
    });
  }

  /** The chart's data, as a table to type into, in a sheet. */
  async showChartData() {
    const data = await this.engine.call("inspect");
    const chart = data?.shape?.chart;
    if (!chart) return;
    const series = chart.series.map((entry) => ({ ...entry }));
    const categories = [...chart.categories];
    const backdrop = this.sheet(`
      <form class="ds-sheet app__chart-sheet" role="dialog" aria-labelledby="chart-title">
        <div class="ds-sheet__body">
          <h2 class="ds-sheet__title" id="chart-title">${escapeHTML(t("Chart.Section.Data"))}</h2>
          <div class="app__chart-grid"></div>
          <div class="app__inspector-buttons">
            <button class="ds-button ds-button--bordered ds-button--xs" type="button" data-add="category">${escapeHTML(t("Chart.Data.AddCategory"))}</button>
            <button class="ds-button ds-button--bordered ds-button--xs" type="button" data-add="series">${escapeHTML(t("Chart.Data.AddSeries"))}</button>
          </div>
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Web.Common.Cancel"))}</button>
          <button class="ds-button ds-button--primary" type="submit">${escapeHTML(t("Web.Common.Done"))}</button>
        </div>
      </form>`);
    const grid = backdrop.querySelector(".app__chart-grid");
    const render = () => {
      grid.innerHTML = `<table class="ds-table app__chart-table"><thead><tr><th>${escapeHTML(chart.kind === "scatter" ? t("Chart.Data.X") : t("Chart.Data.Category"))}</th>${
        series.map((entry, index) => `<th><input class="ds-text-input ds-text-input--xs" data-series="${index}" value="${escapeHTML(entry.name)}" aria-label="${escapeHTML(t("Chart.Data.SeriesName"))}">${
          series.length > 1 ? `<button class="ds-button ds-button--ghost ds-button--xs" type="button" data-remove-series="${index}">${escapeHTML(t("Chart.Data.DeleteSeries"))}</button>` : ""}</th>`).join("")
      }</tr></thead><tbody>${categories.map((category, row) => `<tr><td><input class="ds-text-input ds-text-input--xs" data-category="${row}" value="${escapeHTML(category)}" aria-label="${escapeHTML(t("Chart.Data.Category"))}">${
        categories.length > 1 ? `<button class="ds-button ds-button--ghost ds-button--xs" type="button" data-remove-category="${row}">${escapeHTML(t("Chart.Data.DeleteCategory"))}</button>` : ""}</td>${
        series.map((entry, column) => `<td><input class="ds-text-input ds-text-input--xs ds-numeric" data-value="${row}:${column}" value="${escapeHTML(entry.values[row] ?? "")}" inputmode="decimal"></td>`).join("")
      }</tr>`).join("")}</tbody></table>`;
      for (const input of grid.querySelectorAll("input")) {
        input.addEventListener("input", () => {
          if (input.dataset.series !== undefined) series[Number(input.dataset.series)].name = input.value;
          if (input.dataset.category !== undefined) categories[Number(input.dataset.category)] = input.value;
          if (input.dataset.value !== undefined) {
            const [row, column] = input.dataset.value.split(":").map(Number);
            series[column].values[row] = input.value;
          }
        });
      }
      for (const button of grid.querySelectorAll("[data-remove-series]")) {
        button.addEventListener("click", () => {
          series.splice(Number(button.dataset.removeSeries), 1);
          render();
        });
      }
      for (const button of grid.querySelectorAll("[data-remove-category]")) {
        button.addEventListener("click", () => {
          const row = Number(button.dataset.removeCategory);
          categories.splice(row, 1);
          for (const entry of series) entry.values.splice(row, 1);
          render();
        });
      }
    };
    render();
    backdrop.querySelector('[data-add="category"]').addEventListener("click", () => {
      categories.push(chart.kind === "scatter" ? String(categories.length + 1) : t("Chart.Sample.Category", categories.length + 1));
      for (const entry of series) entry.values.push("");
      render();
    });
    backdrop.querySelector('[data-add="series"]').addEventListener("click", () => {
      series.push({ name: t("Chart.Sample.Series", series.length + 1), values: categories.map(() => "") });
      render();
    });
    backdrop.querySelector("form").addEventListener("submit", async (event) => {
      event.preventDefault();
      dismissSheet(backdrop);
      await this.engine.call("chart", { set: { categories, series } });
    });
  }

  // MARK: - Find

  showFind(replacing) {
    this.findForm.hidden = false;
    this.findForm.classList.toggle("is-replacing", replacing);
    const selected = document.getSelection()?.toString();
    if (selected && !selected.includes("\n")) this.findInput.value = selected;
    this.findIndex = -1;
    this.search();
    this.findInput.focus();
    this.findInput.select();
  }

  findOptions() {
    const options = {};
    for (const option of this.findForm.querySelectorAll("[data-find-option]")) options[option.dataset.findOption] = option.checked;
    return options;
  }

  async search() {
    const text = this.findInput.value;
    this.matches = text ? await this.engine.call("find", { text, ...this.findOptions() }) : [];
    this.findIndex = -1;
    this.updateFindCount();
  }

  updateFindCount() {
    const count = this.matches?.length ?? 0;
    const output = this.root.querySelector(".app__find-count");
    if (!this.findInput.value) output.textContent = "";
    else if (!count) output.textContent = t("Web.Find.NoMatches");
    else output.textContent = this.findIndex >= 0 ? t("Web.Find.Count", this.findIndex + 1, count) : t("Web.Find.Total", count);
  }

  async findAction(action) {
    if (action === "done") {
      this.findForm.hidden = true;
      this.canvas.element.focus();
      return;
    }
    if (this.findForm.hidden) this.showFind(false);
    if (action === "replaceAll") {
      if (!this.findInput.value) return;
      const count = await this.engine.call("replace", { text: this.findInput.value, with: this.replaceInput.value, ...this.findOptions() });
      this.showMessage(t("Find.Count", count), "info");
      await this.search();
      return;
    }
    if (action === "replace" && this.findIndex >= 0 && this.matches?.[this.findIndex]) {
      const match = this.matches[this.findIndex];
      await this.engine.call("replace", { text: this.findInput.value, with: this.replaceInput.value, ...this.findOptions(), only: { slide: match.slide, loc: match.loc, shape: match.shape, cell: match.cell, notes: match.notes } });
      const index = this.findIndex;
      await this.search();
      this.findIndex = Math.min(index, (this.matches?.length ?? 1) - 1) - 1;
      action = "next";
    }
    const matches = this.matches ?? [];
    if (!matches.length) {
      this.updateFindCount();
      return;
    }
    const step = action === "previous" ? -1 : 1;
    this.findIndex = ((this.findIndex < 0 && step < 0 ? 0 : this.findIndex + step) + matches.length) % matches.length;
    const match = matches[this.findIndex];
    // Shows the slide and selects what holds the match.
    await this.canvas.endEditing();
    await this.engine.call("select", { slide: match.slide, shapes: match.select ? [match.select] : [] });
    if (match.notes) {
      this.setPanelVisible("notes", true);
      this.notes.focus();
      this.notes.setSelectionRange(match.loc, match.loc + match.len);
      this.findInput.focus();
    }
    this.updateFindCount();
  }

  // MARK: - Panels

  setPanelVisible(panel, visible, { remember = true } = {}) {
    if (panel === "inspector") {
      const inspector = this.root.querySelector(".app__inspector");
      inspector.hidden = !visible;
      this.root.querySelector("#inspector-toggle").setAttribute("aria-pressed", String(visible));
      if (visible) this.inspector?.refresh({ force: true });
      else this.inspector?.clearMotion();
    } else {
      this.root.classList.toggle(`hides-${panel}`, !visible);
      this.root.querySelector(`[data-command="toggle${panel[0].toUpperCase()}${panel.slice(1)}"]`)?.setAttribute("aria-pressed", String(visible));
    }
    if (remember) writeSetting(panel, visible ? "1" : "0");
  }

  // MARK: - Engine events

  bindEngine() {
    this.engine.addEventListener("state", () => this.update());
    this.engine.addEventListener("document", () => {
      this.updateTitle();
      this.navigator.sizeThumbnails();
    });
    this.engine.addEventListener("content", async (event) => {
      if (!this.document && !event.detail.isNew) return;
      const { changed, pageEdit, isNew } = event.detail;
      if (isNew) {
        this.navigator.clear();
        this.media.clear();
        await this.loadFonts();
      }
      this.navigator.update();
      const current = this.selection.slide;
      // The slide on the canvas draws again unless its change was typed on it.
      if (isNew || (!pageEdit && changed.includes(current))) await this.canvas.refresh();
      this.refreshInspector();
    });
    this.engine.addEventListener("fatal", () => this.crashed());
    this.navigator.addEventListener("pick", (event) => this.pickSlide(event.detail));
    this.navigator.addEventListener("move", (event) => this.engine.call("moveSlides", event.detail));
    this.navigator.addEventListener("moveSection", (event) => this.engine.call("moveSection", event.detail));
    this.navigator.addEventListener("moveToSection", (event) => this.engine.call("moveSlidesToSection", event.detail));
    this.navigator.addEventListener("renameSection", (event) => this.renameSection(event.detail));
    this.navigator.addEventListener("command", (event) => this.run(event.detail));
    this.canvas.addEventListener("command", (event) => this.run(event.detail));
    this.canvas.addEventListener("selection", () => this.refreshInspector());
    this.canvas.addEventListener("comments", () => {
      this.setPanelVisible("inspector", true);
      this.inspector.showPane("comments");
    });
    this.canvas.addEventListener("look", (event) => {
      this.look = event.detail;
      this.updateLook();
      this.refreshInspector();
    });
    this.canvas.addEventListener("editing", () => this.updateLook());
    this.canvas.addEventListener("zoom", (event) => {
      if (this.zoomSelect.value === "fit") return;
      const zoom = event.detail;
      const preset = [...this.zoomSelect.options].find((option) => Math.abs(Number(option.value) - zoom) < 0.005);
      if (preset) this.zoomSelect.value = preset.value;
    });
    this.canvas.addEventListener("contextmenu", (event) => {
      const items = this.canvasMenu(event.detail.shape);
      if (!items) return;
      event.detail.event.preventDefault();
      openMenu(items, { x: event.detail.event.clientX, y: event.detail.event.clientY }, { placement: "point" });
    });
    this.canvas.element.addEventListener("paste", (event) => {
      if (this.canvas.editing) return;
      const file = [...(event.clipboardData?.files ?? [])].find((candidate) => candidate.type.startsWith("image/"));
      const html = event.clipboardData?.getData("text/html");
      if (!file && !html) return;
      event.preventDefault();
      if (!file) return this.pasteHTML(html);
      file.arrayBuffer().then((buffer) => this.insertPictureBytes(new Uint8Array(buffer), file.name));
    });
    this.inspector.addEventListener("format", (event) => this.format(event.detail));
    this.slideshow.addEventListener("end", async (event) => {
      const timings = this.slideshow.timings;
      if (timings && Object.keys(timings).length && window.confirm(t("Play.KeepTimings"))) {
        await this.engine.call("applyTimings", { timings });
      }
      // Back to editing where the presenter left off.
      if (event.detail && event.detail !== this.selection.slide) await this.engine.call("select", { slide: event.detail, shapes: [] });
      this.canvas.element.focus();
    });
  }

  refreshInspector() {
    clearTimeout(this.inspectorTimer);
    this.inspectorTimer = setTimeout(() => this.inspector.refresh(), 60);
  }

  updateLook() {
    const toolbar = this.root.querySelector("#toolbar");
    const look = this.look ?? {};
    for (const command of ["bold", "italic", "underline"]) {
      toolbar.querySelector(`[data-command="${command}"]`).setAttribute("aria-pressed", String(Boolean(look[command])));
    }
  }

  update() {
    const state = this.engine.state;
    if (!state) return;
    const toolbar = this.root.querySelector("#toolbar");
    toolbar.querySelector('[data-command="undo"]').disabled = !state.canUndo && !this.canvas.editing;
    toolbar.querySelector('[data-command="redo"]').disabled = !state.canRedo;
    this.updateTitle();
    this.updateStatus();
    if (this.canvas.slideID && this.canvas.slideID !== state.sel.slide) {
      this.canvas.refresh({ keepEditing: false });
      this.navigator.update();
      this.navigator.reveal();
    } else {
      this.canvas.syncSelection();
    }
    this.updateNotes();
    if (this.hasUnkeptChanges && !this.autosaveTimer) this.scheduleAutosave();
  }

  /** The notes of the slide being edited, unless they're being typed. */
  async updateNotes() {
    const slide = this.selection.slide;
    if (!slide || document.activeElement === this.notes) return;
    if (this.notesSlide === slide && this.notesRev === this.currentSlide()?.rev) return;
    const revision = this.currentSlide()?.rev;
    const timeline = await this.engine.call("timeline", { slide }).catch(() => null);
    if (timeline && document.activeElement !== this.notes && slide === this.selection.slide && revision === this.currentSlide()?.rev) {
      this.notesSlide = slide;
      this.notesRev = revision;
      this.notes.value = timeline.notes ?? "";
    }
  }

  async flushNotes() {
    if (!this.notesTimer) return;
    clearTimeout(this.notesTimer);
    this.notesTimer = null;
    await this.engine.call("setNotes", { slide: this.notesSlide, text: this.notes.value });
  }

  updateStatus() {
    const status = this.root.querySelector(".app__status-slide");
    const slides = this.engine.state?.slides ?? [];
    const index = slides.findIndex((slide) => slide.id === this.selection.slide);
    status.textContent = this.document && index >= 0 ? t("Slideshow.Position", index + 1, slides.length) : "";
  }

  updateTitle() {
    const name = this.document?.name ?? "Dazzle";
    this.titleElement.textContent = name;
    const edited = this.engine.state?.edited;
    const status = this.document ? (edited ? t("Web.Document.Edited") : this.document.handle ? t("Web.Document.Saved") : "") : "";
    // Says the masters and layouts are what is being edited.
    this.subtitleElement.textContent = this.document && this.engine.state?.masterView ? [t("MasterView.Title"), status].filter(Boolean).join(" — ") : status;
    document.title = this.document ? `${name}${edited ? " — " + t("Web.Document.Edited") : ""}` : "Dazzle";
  }

  async loadFonts() {
    for (const face of this.fontFaces ?? []) document.fonts.delete(face);
    this.fontFaces = [];
    // Their bytes too, for drawing slides as pictures, which can't use the page's fonts.
    this.fontFiles = [];
    if (!this.engine.info?.hasEmbeddedFonts) return;
    const { result, payload } = await this.engine.call("fonts").catch(() => ({ result: [] }));
    for (const font of result ?? []) {
      const bytes = payload.slice(font.offset, font.offset + font.length);
      const face = new FontFace(font.family, bytes, {
        weight: font.bold ? "700" : "400", style: font.italic ? "italic" : "normal",
      });
      try {
        document.fonts.add(await face.load());
        this.fontFaces.push(face);
        this.fontFiles.push({ family: font.family, bold: font.bold, italic: font.italic, bytes });
      } catch {
        // A font the browser can't read is drawn in another.
      }
    }
  }

  // MARK: - Messages

  showMessage(text, kind = "info", { action = null, sticky = false } = {}) {
    if (!text || this.hasCrashed) return;
    const banner = document.createElement("div");
    banner.className = `ds-notification ds-notification--${kind === "info" ? "info" : kind} app__banner`;
    banner.setAttribute("role", kind === "error" ? "alert" : "status");
    banner.innerHTML = `${icon(kind === "error" ? "error" : kind === "warning" ? "warning" : "info", "ds-icon--20")}<div></div>
      <span class="app__banner-actions"></span>`;
    banner.querySelector("div").textContent = text;
    const actions = banner.querySelector(".app__banner-actions");
    if (action) {
      const button = document.createElement("button");
      button.className = "ds-button ds-button--bordered ds-button--xs";
      button.textContent = action.label;
      button.addEventListener("click", () => {
        banner.remove();
        action.run();
      });
      actions.append(button);
    }
    const close = document.createElement("button");
    close.className = "ds-button ds-button--ghost ds-button--icon ds-button--xs";
    close.innerHTML = icon("close");
    close.ariaLabel = close.title = t("Web.Common.Close");
    close.addEventListener("click", () => banner.remove());
    actions.append(close);
    this.banners.append(banner);
    if (!sticky) setTimeout(() => banner.remove(), kind === "error" ? 8000 : 5000);
  }

  /** What the presentation has that Dazzle keeps but can't show or edit, and what a Keynote document lost on the way in. */
  showNotices({ always = false } = {}) {
    const info = this.engine.info;
    if (!info) return;
    if (info.unsupported?.length) {
      this.showMessage(`${t("Notice.UnsupportedFeatures.Intro")} ${info.unsupported.join(" ")}`, "info", { sticky: always });
    }
    if (info.omissions?.length) {
      this.showMessage(`${t("Notice.Omitted.Intro")} ${info.omissions.join(" ")}`, "warning", { sticky: always });
    }
    const substitutions = this.fontSubstitutions();
    if (substitutions.length) {
      this.showMessage(`${t("Notice.Fonts.Intro")} ${substitutions.join(", ")}`, "info", { sticky: always });
    }
  }

  /** The presentation's typefaces this device doesn't have, each as "Requested → what it's set in". */
  fontSubstitutions() {
    const typefaces = this.engine.info?.typefaces ?? [];
    if (!typefaces.length) return [];
    // Typefaces are checked once each, as a check measures text.
    this.installedTypefaces ??= new Map();
    const has = (family) => {
      if (!this.installedTypefaces.has(family)) this.installedTypefaces.set(family, isInstalled(family));
      return this.installedTypefaces.get(family);
    };
    const generic = { sans: "Notice.Fonts.Generic.Sans", serif: "Notice.Fonts.Generic.Serif", monospace: "Notice.Fonts.Generic.Monospace" }; // design-lint-allow (document content)
    return typefaces.filter((family) => !has(family)).map((family) => {
      const substitute = substituteFor(family, has);
      return `${family} → ${substitute.family ?? t(generic[substitute.generic])}`;
    });
  }

  /** A window-modal sheet from `html`, added to the window, closing on Escape or its Cancel button. */
  sheet(html) {
    const backdrop = document.createElement("div");
    backdrop.className = "ds-sheet-backdrop app__sheet-backdrop";
    backdrop.innerHTML = html;
    if (this.hasCrashed) return backdrop;
    backdrop.addEventListener("keydown", (event) => event.key === "Escape" && dismissSheet(backdrop));
    backdrop.querySelector("[data-cancel]")?.addEventListener("click", () => dismissSheet(backdrop));
    this.root.append(backdrop);
    backdrop.querySelector("input, [type=submit], button")?.focus();
    return backdrop;
  }

  /** Once the engine has trapped nothing more can be done but reload. */
  crashed() {
    if (this.hasCrashed) return;
    this.slideshow.end();
    for (const sheet of this.root.querySelectorAll(".ds-sheet-backdrop")) sheet.remove();
    this.banners.replaceChildren();
    this.hasCrashed = true;
    const backdrop = document.createElement("div");
    backdrop.className = "ds-sheet-backdrop app__sheet-backdrop";
    backdrop.innerHTML = `
      <div class="ds-sheet ds-alert" role="alertdialog" aria-labelledby="crash-message">
        <div class="ds-sheet__body">
          <svg class="ds-alert__icon" viewBox="0 0 16 16" aria-hidden="true">${ICONS.warning}</svg>
          <div><p class="ds-sheet__message" id="crash-message">${escapeHTML(t("Web.Error.Engine"))}</p></div>
        </div>
        <div class="ds-sheet__buttons"><button class="ds-button ds-button--primary" type="button">${escapeHTML(t("Web.Error.Reload"))}</button></div>
      </div>`;
    const reload = backdrop.querySelector("button");
    reload.addEventListener("click", () => location.reload());
    backdrop.addEventListener("keydown", (event) => event.key === "Tab" && event.preventDefault());
    this.root.append(backdrop);
    reload.focus();
  }

  showAbout() {
    const backdrop = this.sheet(`
      <div class="ds-sheet ds-alert app__about" role="alertdialog" aria-labelledby="about-title" aria-describedby="about-message">
        <div class="ds-sheet__body">
          <img class="app__about-icon" src="app/icons/icon.svg" width="48" height="48" alt="" draggable="false">
          <div>
            <h2 class="ds-sheet__title" id="about-title">Dazzle</h2>
            <p class="ds-caption app__about-version"></p>
            <p class="ds-sheet__message" id="about-message"></p>
            <p class="ds-sheet__message app__about-suite"><a href="https://atelier.ktgk.app" target="_blank" rel="noopener"></a></p>
          </div>
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-source>${escapeHTML(t("Toolbar.SourceCode"))}</button>
          <button class="ds-button ds-button--primary" type="button" data-cancel>${escapeHTML(t("Web.Common.Close"))}</button>
        </div>
      </div>`);
    backdrop.querySelector("#about-message").textContent = t("Web.About.Message");
    backdrop.querySelector(".app__about-version").textContent = t("Web.About.Version", self.DAZZLE_APP_VERSION ?? "");
    backdrop.querySelector(".app__about-suite a").textContent = t("Web.About.Suite");
    backdrop.querySelector("[data-source]").addEventListener("click", () => window.open(SOURCE_CODE_URL, "_blank", "noopener"));
    backdrop.querySelector("[data-cancel]").focus();
  }

  /**
   * Custom Shows: the presentation's named selections of slides. Shows are made,
   * renamed and removed on the left; on the right, a show's slides are picked and
   * put in order. Each change is made at once, and can be undone.
   */
  showCustomShows() {
    let selected = this.engine.info?.customShows?.[0]?.id ?? null;
    const backdrop = this.sheet(`
      <form class="ds-sheet app__custom-shows-sheet" role="dialog" aria-labelledby="cs-title">
        <div class="ds-sheet__body">
          <h2 class="ds-sheet__title" id="cs-title">${escapeHTML(t("CustomShow.Title"))}</h2>
          <div class="app__custom-shows"></div>
          <p class="ds-caption app__note">${escapeHTML(t("CustomShow.Footer"))}</p>
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-play>${escapeHTML(t("CustomShow.Play"))}</button>
          <button class="ds-button ds-button--primary" type="submit">${escapeHTML(t("Web.Common.Done"))}</button>
        </div>
      </form>`);
    const body = backdrop.querySelector(".app__custom-shows");
    const slideLabel = (id) => {
      const slide = (this.engine.info?.outline ?? []).find((entry) => entry.id === id);
      return slide ? `${slide.number}. ${slide.title || t("Slide.Untitled")}` : "";
    };
    const render = () => {
      const shows = this.engine.info?.customShows ?? [];
      if (!shows.some((show) => show.id === selected)) selected = shows[0]?.id ?? null;
      const show = shows.find((entry) => entry.id === selected);
      const outline = this.engine.info?.outline ?? [];
      body.innerHTML = `
        <div class="app__custom-shows-list">
          <nav class="ds-source-list" aria-label="${escapeHTML(t("CustomShow.Title"))}">${shows.map((entry) => `
            <button class="ds-source-list__item" type="button" data-show="${entry.id}" aria-selected="${entry.id === selected}">${escapeHTML(entry.name)}<span class="ds-source-list__count">${entry.slides.length}</span></button>`).join("")}
          </nav>
          <span class="app__inspector-buttons">
            <button class="ds-button ds-button--bordered ds-button--xs" type="button" data-op="new">${escapeHTML(t("CustomShow.New"))}</button>
            <button class="ds-button ds-button--bordered ds-button--xs" type="button" data-op="duplicate"${show ? "" : " disabled"}>${escapeHTML(t("CustomShow.Duplicate"))}</button>
            <button class="ds-button ds-button--bordered ds-button--xs" type="button" data-op="delete"${show ? "" : " disabled"}>${escapeHTML(t("CustomShow.Delete"))}</button>
          </span>
        </div>
        ${show ? `<div class="app__custom-show">
          <label class="ds-form app__custom-show-name"><span class="ds-form__label">${escapeHTML(t("CustomShow.Name"))}</span><span class="ds-form__control"><input class="ds-text-input ds-text-input--xs" name="name" value="${escapeHTML(show.name)}"></span></label>
          <div class="app__custom-show-columns">
            <div class="app__custom-show-table"><table class="ds-table"><thead><tr><th>${escapeHTML(t("CustomShow.AllSlides"))}</th></tr></thead><tbody>${outline.map((slide) => `
              <tr><td><label class="ds-check"><input type="checkbox" data-include="${slide.id}"${show.slides.includes(slide.id) ? " checked" : ""}>${escapeHTML(slideLabel(slide.id))}</label></td></tr>`).join("")}
            </tbody></table></div>
            <div class="app__custom-show-table"><table class="ds-table"><thead><tr><th colspan="2">${escapeHTML(t("CustomShow.InShow"))}</th></tr></thead><tbody>${show.slides.length ? show.slides.map((id, index) => `
              <tr><td>${escapeHTML(slideLabel(id))}</td><td class="app__custom-show-moves">
                <button class="ds-button ds-button--ghost ds-button--icon ds-button--xs" type="button" data-move="${index}:-1"${index ? "" : " disabled"} aria-label="${escapeHTML(t("CustomShow.MoveUp"))}" title="${escapeHTML(t("CustomShow.MoveUp"))}">${icon("chevronUp")}</button>
                <button class="ds-button ds-button--ghost ds-button--icon ds-button--xs" type="button" data-move="${index}:1"${index < show.slides.length - 1 ? "" : " disabled"} aria-label="${escapeHTML(t("CustomShow.MoveDown"))}" title="${escapeHTML(t("CustomShow.MoveDown"))}">${icon("chevronDown")}</button>
                <button class="ds-button ds-button--ghost ds-button--icon ds-button--xs" type="button" data-remove="${index}" aria-label="${escapeHTML(t("CustomShow.Remove"))}" title="${escapeHTML(t("CustomShow.Remove"))}">${icon("close")}</button>
              </td></tr>`).join("") : `<tr><td class="ds-caption">${escapeHTML(t("CustomShow.Empty"))}</td></tr>`}
            </tbody></table></div>
          </div>
        </div>` : ""}`;
      backdrop.querySelector("[data-play]").disabled = !show?.slides.length;
      const setSlides = (slides) => this.engine.call("setCustomShowSlides", { id: selected, slides }).then(render);
      for (const button of body.querySelectorAll("[data-show]")) {
        button.addEventListener("click", () => {
          selected = Number(button.dataset.show);
          render();
        });
      }
      body.querySelector('[data-op="new"]').addEventListener("click", async () => {
        const first = this.selection.slide ? [this.selection.slide] : [];
        selected = await this.engine.call("addCustomShow", { slides: first });
        render();
        body.querySelector('input[name="name"]')?.select();
      });
      body.querySelector('[data-op="duplicate"]').addEventListener("click", async () => {
        await this.engine.call("duplicateCustomShow", { id: selected });
        selected = (this.engine.info?.customShows ?? []).at(-1)?.id ?? selected;
        render();
      });
      body.querySelector('[data-op="delete"]').addEventListener("click", () => this.engine.call("deleteCustomShow", { id: selected }).then(render));
      body.querySelector('input[name="name"]')?.addEventListener("change", (event) => {
        this.engine.call("renameCustomShow", { id: selected, name: event.target.value }).then(render);
      });
      for (const box of body.querySelectorAll("[data-include]")) {
        box.addEventListener("change", () => {
          const id = box.dataset.include;
          setSlides(box.checked ? [...show.slides, id] : show.slides.filter((entry) => entry !== id));
        });
      }
      for (const button of body.querySelectorAll("[data-move]")) {
        button.addEventListener("click", () => {
          const [index, step] = button.dataset.move.split(":").map(Number);
          const slides = [...show.slides];
          const [moving] = slides.splice(index, 1);
          slides.splice(index + step, 0, moving);
          setSlides(slides);
        });
      }
      for (const button of body.querySelectorAll("[data-remove]")) {
        button.addEventListener("click", () => setSlides(show.slides.filter((_, index) => index !== Number(button.dataset.remove))));
      }
    };
    render();
    backdrop.querySelector("[data-play]").addEventListener("click", async () => {
      document.activeElement?.blur();
      await dismissSheet(backdrop);
      if (selected != null) this.play(null, { customShow: selected });
    });
    backdrop.querySelector("form").addEventListener("submit", (event) => {
      event.preventDefault();
      document.activeElement?.blur();
      dismissSheet(backdrop);
    });
  }

  /** The date, slide number and footer, on this slide or every slide. */
  async showHeaderFooter() {
    const data = await this.engine.call("inspect");
    const settings = data?.headerFooter ?? {};
    const formats = this.engine.info?.choices?.dateFormats ?? [];
    const backdrop = this.sheet(`
      <form class="ds-sheet" role="dialog" aria-labelledby="hf-title">
        <div class="ds-sheet__body">
          <h2 class="ds-sheet__title" id="hf-title">${escapeHTML(t("Panel.HeaderFooter.Title"))}</h2>
          <div class="ds-form app__header-footer">
            <span class="ds-form__label"></span><span class="ds-form__control"><label class="ds-check"><input type="checkbox" name="date"${settings.date ? " checked" : ""}>${escapeHTML(t("HeaderFooter.Date"))}</label></span>
            <span class="ds-form__label"></span><span class="ds-form__control"><label class="ds-radio"><input type="radio" name="updates" value="1"${settings.updates !== false ? " checked" : ""}>${escapeHTML(t("HeaderFooter.Automatic"))}</label>
              <span class="ds-popup ds-popup--xs"><select class="ds-popup__select" name="dateFormat" aria-label="${escapeHTML(t("HeaderFooter.Format"))}">${formats.map((format) => `<option value="${format.id}"${format.id === settings.dateFormat ? " selected" : ""}>${escapeHTML(format.label)}</option>`).join("")}</select>${icon("chevronDown", "ds-popup__chevron")}</span></span>
            <span class="ds-form__label"></span><span class="ds-form__control"><label class="ds-radio"><input type="radio" name="updates" value="0"${settings.updates === false ? " checked" : ""}>${escapeHTML(t("HeaderFooter.Fixed"))}</label>
              <input class="ds-text-input ds-text-input--xs" name="fixedDate" value="${escapeHTML(settings.fixedDate ?? "")}" aria-label="${escapeHTML(t("HeaderFooter.FixedDate"))}"></span>
            <span class="ds-form__label"></span><span class="ds-form__control"><label class="ds-check"><input type="checkbox" name="number"${settings.number ? " checked" : ""}>${escapeHTML(t("HeaderFooter.SlideNumber"))}</label></span>
            <span class="ds-form__label"></span><span class="ds-form__control"><label class="ds-check"><input type="checkbox" name="footer"${settings.footer ? " checked" : ""}>${escapeHTML(t("HeaderFooter.Footer"))}</label></span>
            <span class="ds-form__label"></span><span class="ds-form__control"><input class="ds-text-input ds-text-input--xs" name="footerText" value="${escapeHTML(settings.footerText ?? "")}" aria-label="${escapeHTML(t("HeaderFooter.FooterText"))}" placeholder="${escapeHTML(t("HeaderFooter.FooterText"))}"></span>
            <span class="ds-form__label"></span><span class="ds-form__control"><label class="ds-check"><input type="checkbox" name="hideOnTitle">${escapeHTML(t("HeaderFooter.HideOnTitle"))}</label></span>
          </div>
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Web.Common.Cancel"))}</button>
          <button class="ds-button" type="submit" value="one">${escapeHTML(t("HeaderFooter.Apply"))}</button>
          <button class="ds-button ds-button--primary" type="submit" value="all">${escapeHTML(t("HeaderFooter.ApplyToAll"))}</button>
        </div>
      </form>`);
    const form = backdrop.querySelector("form");
    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      const values = new FormData(form);
      dismissSheet(backdrop);
      await this.engine.call("headerFooter", {
        date: values.get("date") === "on", updates: values.get("updates") !== "0", dateFormat: values.get("dateFormat"),
        fixedDate: values.get("fixedDate") ?? "", number: values.get("number") === "on", footer: values.get("footer") === "on",
        footerText: values.get("footerText") ?? "", hideOnTitle: values.get("hideOnTitle") === "on", toAll: event.submitter?.value === "all",
      });
    });
  }

  /** Theme Colours & Fonts: the theme's twelve colours and its heading and body fonts, which every slide follows. */
  async showTheme() {
    const data = await this.engine.call("inspect");
    const theme = data?.themeSettings;
    if (!theme?.canEdit) return;
    const families = [...new Set([...(this.engine.info?.fonts ?? []), ...installedFamilies()])].sort((a, b) => a.localeCompare(b, language));
    const fontPopup = (name, label, selected) => {
      const choices = families.includes(selected) ? families : [selected, ...families];
      return `<span class="ds-popup ds-popup--xs"><select class="ds-popup__select" name="${name}" aria-label="${escapeHTML(label)}">${
        choices.map((family) => `<option value="${escapeHTML(family)}"${family === selected ? " selected" : ""}>${escapeHTML(family)}</option>`).join("")
      }</select>${icon("chevronDown", "ds-popup__chevron")}</span>`;
    };
    const backdrop = this.sheet(`
      <form class="ds-sheet" role="dialog" aria-labelledby="theme-title">
        <div class="ds-sheet__body">
          <h2 class="ds-sheet__title" id="theme-title">${escapeHTML(t("Panel.Theme.Title"))}</h2>
          <div class="ds-form app__theme">
            <span class="ds-form__label"><strong>${escapeHTML(t("Theme.Colors"))}</strong></span><span class="ds-form__control"></span>
            ${theme.colors.map((color) => `<span class="ds-form__label">${escapeHTML(color.label)}</span><span class="ds-form__control"><input type="color" class="ds-color-well" name="color.${color.slot}" value="${color.color}" aria-label="${escapeHTML(color.label)}"></span>`).join("")}
            <span class="ds-form__label"><strong>${escapeHTML(t("Theme.Fonts"))}</strong></span><span class="ds-form__control"></span>
            <span class="ds-form__label">${escapeHTML(t("Theme.HeadingFont"))}</span><span class="ds-form__control">${fontPopup("heading", t("Theme.HeadingFont"), theme.heading)}</span>
            <span class="ds-form__label">${escapeHTML(t("Theme.BodyFont"))}</span><span class="ds-form__control">${fontPopup("body", t("Theme.BodyFont"), theme.body)}</span>
          </div>
          <p class="ds-sheet__message">${escapeHTML(t("Theme.Footer"))}</p>
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Web.Common.Cancel"))}</button>
          <button class="ds-button ds-button--primary" type="submit">${escapeHTML(t("Common.OK"))}</button>
        </div>
      </form>`);
    const form = backdrop.querySelector("form");
    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      const values = new FormData(form);
      dismissSheet(backdrop);
      // Only what was changed, so a colour left alone keeps its exact value.
      const colors = {};
      for (const color of theme.colors) {
        const value = values.get(`color.${color.slot}`);
        if (value && value.toLowerCase() !== color.color.toLowerCase()) colors[color.slot] = value;
      }
      await this.engine.call("setTheme", { colors, heading: values.get("heading"), body: values.get("body") });
    });
  }

  /** The presentation's title, author and the rest, and when it was created and last saved. */
  async showProperties() {
    const properties = await this.engine.call("properties");
    if (!properties) return;
    const fields = [
      ["title", "Properties.Title"], ["subject", "Properties.Subject"], ["author", "Properties.Author"], ["company", "Properties.Company"],
      ["keywords", "Properties.Keywords"], ["category", "Properties.Category"],
    ];
    const row = (label, control) => `<span class="ds-form__label">${escapeHTML(label)}</span><span class="ds-form__control">${control}</span>`;
    const when = (value) => value ? new Date(value).toLocaleString(language, { dateStyle: "medium", timeStyle: "short" }) : "—";
    const history = [
      ["Properties.Created", when(properties.created)], ["Properties.Modified", when(properties.modified)],
      ["Properties.LastModifiedBy", properties.lastModifiedBy || "—"],
      ...(properties.revision != null ? [["Properties.Revision", String(properties.revision)]] : []),
      ...(properties.application ? [["Properties.Application", properties.application]] : []),
    ];
    const backdrop = this.sheet(`
      <form class="ds-sheet" role="dialog" aria-labelledby="properties-title">
        <div class="ds-sheet__body">
          <h2 class="ds-sheet__title" id="properties-title">${escapeHTML(t("Panel.Properties.Title"))}</h2>
          <div class="ds-form app__properties">
            ${fields.map(([key, label]) => row(t(label), `<input class="ds-text-input ds-text-input--xs" name="${key}" value="${escapeHTML(properties[key] ?? "")}" aria-label="${escapeHTML(t(label))}">`)).join("")}
            ${row(t("Properties.Comments"), `<textarea class="ds-text-input" name="comments" rows="3" aria-label="${escapeHTML(t("Properties.Comments"))}">${escapeHTML(properties.comments ?? "")}</textarea>`)}
            ${history.map(([label, value]) => row(t(label), `<span>${escapeHTML(value)}</span>`)).join("")}
          </div>
          ${properties.keynote ? `<p class="ds-caption">${escapeHTML(t("Properties.Keynote.Footer"))}</p>` : ""}
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Web.Common.Cancel"))}</button>
          <button class="ds-button ds-button--primary" type="submit">${escapeHTML(t("Common.OK"))}</button>
        </div>
      </form>`);
    const form = backdrop.querySelector("form");
    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      const values = Object.fromEntries([...fields.map(([key]) => key), "comments"].map((key) => [key, String(new FormData(form).get(key) ?? "")]));
      dismissSheet(backdrop);
      await this.engine.call("setProperties", values);
    });
  }

  /** How everything on the slides should change size with them. Resolves with "maximize", "ensureFit" or null. */
  askScaling() {
    return new Promise((resolve) => {
      const backdrop = this.sheet(`
        <div class="ds-sheet ds-alert" role="alertdialog" aria-labelledby="scale-title" aria-describedby="scale-message">
          <div class="ds-sheet__body"><div>
            <h2 class="ds-sheet__title" id="scale-title">${escapeHTML(t("SlideSize.Scaling.Title"))}</h2>
            <p class="ds-sheet__message" id="scale-message">${escapeHTML(t("SlideSize.Scaling.Message"))}</p>
          </div></div>
          <div class="ds-sheet__buttons">
            <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Common.Cancel"))}</button>
            <button class="ds-button" type="button" data-scaling="maximize">${escapeHTML(t("SlideSize.Scaling.Maximize"))}</button>
            <button class="ds-button ds-button--primary" type="button" data-scaling="ensureFit">${escapeHTML(t("SlideSize.Scaling.EnsureFit"))}</button>
          </div>
        </div>`);
      backdrop.querySelector("[data-cancel]").addEventListener("click", () => resolve(null));
      backdrop.addEventListener("keydown", (event) => event.key === "Escape" && resolve(null));
      for (const button of backdrop.querySelectorAll("[data-scaling]")) {
        button.addEventListener("click", () => {
          dismissSheet(backdrop);
          resolve(button.dataset.scaling);
        });
      }
    });
  }

  /** Shows the menu bar's Update button. */
  offerUpdate(download) {
    this.updateButton.hidden = false;
    this.menuBarOverflow.layout();
    this.updateButton.onclick = () => this.showUpdate(download);
  }

  showUpdate(download) {
    const backdrop = this.sheet(`
      <div class="ds-sheet" role="dialog" aria-labelledby="update-title" aria-describedby="update-message">
        <div class="ds-sheet__body app__update-body">
          <h2 class="ds-sheet__title" id="update-title">${escapeHTML(t("Web.Update.Title"))}</h2>
          <p class="ds-sheet__message" id="update-message"></p>
          <div class="ds-progress" role="progressbar" aria-labelledby="update-title" aria-valuemin="0" aria-valuemax="100" aria-valuenow="0"><div class="ds-progress__bar"></div></div>
        </div>
        <div class="ds-sheet__buttons">
          <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Web.Common.Cancel"))}</button>
          <button class="ds-button ds-button--primary" type="button" data-retry hidden>${escapeHTML(t("Web.Update.TryAgain"))}</button>
        </div>
      </div>`);
    const message = backdrop.querySelector("#update-message");
    const progress = backdrop.querySelector(".ds-progress");
    const retry = backdrop.querySelector("[data-retry]");
    const setProgress = (fraction) => {
      const percent = Math.round(Math.min(Math.max(fraction, 0), 1) * 100);
      progress.style.setProperty("--ds-progress", `${percent}%`);
      progress.setAttribute("aria-valuenow", String(percent));
    };
    let open = true;
    backdrop.querySelector("[data-cancel]").addEventListener("click", () => {
      // The download carries on in the service worker; the next attempt picks up from there.
      open = false;
    });
    const attempt = async () => {
      message.textContent = t("Web.Update.Downloading");
      retry.hidden = true;
      progress.hidden = false;
      setProgress(0);
      try {
        await download((fraction) => open && setProgress(fraction));
      } catch {
        if (!open) return;
        message.textContent = t("Web.Update.Failed");
        progress.hidden = true;
        retry.hidden = false;
        retry.focus();
        return;
      }
      if (!open) return;
      if (!(await this.flushAutosave())) return;
      location.reload();
    };
    retry.addEventListener("click", attempt);
    attempt();
  }

  /** A window-modal sheet asking for one line of text. Resolves with it, or null on Cancel. */
  askText(title, value, confirmLabel) {
    return new Promise((resolve) => {
      const backdrop = this.sheet(`
        <form class="ds-sheet" role="dialog" aria-labelledby="ask-title">
          <div class="ds-sheet__body">
            <h2 class="ds-sheet__title" id="ask-title"></h2>
            <input class="ds-text-input" spellcheck="false" aria-labelledby="ask-title">
          </div>
          <div class="ds-sheet__buttons">
            <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Web.Common.Cancel"))}</button>
            <button class="ds-button ds-button--primary" type="submit"></button>
          </div>
        </form>`);
      backdrop.querySelector("#ask-title").textContent = title;
      backdrop.querySelector('[type="submit"]').textContent = confirmLabel;
      const input = backdrop.querySelector("input");
      input.value = value;
      backdrop.querySelector("[data-cancel]").addEventListener("click", () => resolve(null));
      backdrop.querySelector("form").addEventListener("submit", (event) => {
        event.preventDefault();
        dismissSheet(backdrop);
        resolve(input.value.trim() || null);
      });
      input.focus();
      const dot = value.lastIndexOf(".");
      input.setSelectionRange(0, dot > 0 ? dot : value.length);
    });
  }

  /** Asks how many rows and columns a new table has. */
  applyAppearance(value) {
    if (value) document.documentElement.dataset.theme = value;
    else delete document.documentElement.dataset.theme;
    writeSetting("appearance", value);
  }

  // MARK: - Keyboard

  bindKeyboard() {
    window.addEventListener("keydown", (event) => {
      if (this.slideshow.active) return;
      const mod = isApple ? event.metaKey : event.ctrlKey;
      if (!mod) return;
      // Option changes the character a letter types on a Mac, so letters are read by their key.
      // AltGr (Ctrl+Alt elsewhere) types letters, which are not shortcuts.
      if (event.getModifierState?.("AltGraph")) return;
      const key = isApple && event.altKey && /^Key[A-Z]$/.test(event.code) ? event.code.slice(3).toLowerCase() : event.key.toLowerCase();
      const inField = event.target instanceof HTMLInputElement || event.target instanceof HTMLSelectElement || event.target instanceof HTMLTextAreaElement;
      let map;
      if (isApple && event.ctrlKey) {
        // ⌃⌘ shortcuts, as on the Mac; the rest (⌃⌘F, full screen) are the browser's.
        map = { "=": "superscript", "+": "superscript", "-": "subscript", s: "toggleNavigator" };
      } else {
        map = {
          n: event.altKey ? "toggleNotes" : event.shiftKey ? "newSlide" : "new", o: "open", s: event.shiftKey ? "saveAs" : "save", w: "close", p: "print",
          z: event.shiftKey ? "redo" : "undo", y: "redo", i: event.altKey ? "toggleInspector" : event.shiftKey ? "insertPicture" : "italic",
          b: event.altKey && event.shiftKey ? "backward" : event.shiftKey ? "back" : "bold",
          u: "underline", f: event.altKey ? (event.shiftKey ? "forward" : "findReplace") : event.shiftKey ? "front" : "find",
          g: event.altKey ? (event.shiftKey ? "ungroup" : "group") : event.shiftKey ? "findPrevious" : "findNext",
          "=": "zoomIn", "+": event.shiftKey ? "bigger" : "zoomIn", "-": event.altKey ? "zoomOut" : "smaller", "0": "actualSize", "9": "zoomToFit",
          "]": "indent", "[": "outdent", d: "duplicate", a: event.shiftKey ? "deselectAll" : "selectAll",
          c: "copy", x: "cut", v: "paste", enter: event.altKey ? (event.shiftKey ? "playFromStart" : "play") : null,
          // ⌘| centres text; ⌘{ and ⌘}, which align left and right on the Mac, switch the browser's tabs.
          "|": "alignCenter", "\\": event.shiftKey ? "alignCenter" : null,
          arrowup: event.altKey ? "previousSlide" : null, arrowdown: event.altKey ? "nextSlide" : null,
        };
      }
      const command = map[key];
      if (!command) return;
      // Fields keep their own undo, clipboard, select all, text styling and moving the caret.
      if (inField && ["undo", "redo", "bold", "italic", "underline", "superscript", "subscript", "alignCenter", "copy", "cut", "paste", "selectAll", "previousSlide", "nextSlide"].includes(command)) return;
      // Typing on the slide keeps the browser's own clipboard, undo and caret movement while it lasts.
      if (this.canvas.editing && ["copy", "cut", "paste", "undo", "redo", "previousSlide", "nextSlide"].includes(command)) return;
      if (["copy", "cut", "paste"].includes(command) && !this.hasDocument) return;
      event.preventDefault();
      this.run(command);
    });
  }

  // MARK: - Documents

  async refreshRecents() {
    this.recents = await storage.recentDocuments();
    if (!this.document) this.renderStart();
  }

  showStart() {
    this.document = null;
    this.look = {};
    this.root.classList.add("is-empty");
    this.toolbarOverflow.layout();
    this.start.hidden = false;
    this.findForm.hidden = true;
    this.inspector.clearMotion();
    this.canvas.dispose();
    this.navigator.clear();
    this.updateTitle();
    this.updateStatus();
    this.root.querySelector(".app__inspector").replaceChildren();
    this.refreshRecents();
  }

  renderStart() {
    const recents = this.recents ?? [];
    const relative = new Intl.RelativeTimeFormat(language, { numeric: "auto" });
    const when = (time) => {
      const minutes = Math.round((time - Date.now()) / 60000);
      if (Math.abs(minutes) < 60) return relative.format(minutes, "minute");
      const hours = Math.round(minutes / 60);
      if (Math.abs(hours) < 24) return relative.format(hours, "hour");
      return new Intl.DateTimeFormat(language, { dateStyle: "medium" }).format(time);
    };
    this.start.innerHTML = `
      <div class="app__start-inner">
        <h1 class="ds-heading-04">Dazzle</h1>
        <p class="ds-body app__start-intro"></p>
        <div class="app__start-actions">
          <button class="ds-button ds-button--primary" data-start="new">${escapeHTML(t("Launch.NewPresentation"))}</button>
          <button class="ds-button ds-button--bordered" data-start="open">${escapeHTML(t("Menu.File.Open"))}</button>
        </div>
        <h2 class="ds-heading-compact app__start-heading">${escapeHTML(t("Menu.File.OpenRecent"))}</h2>
        ${recents.length ? `<table class="ds-table app__recents"><tbody>
          ${recents.map((record) => {
            const name = record.draftAt && !record.handle ? record.draftName ?? record.name : record.name;
            return `<tr data-id="${record.id}" tabindex="0">
            <td>${icon("presentation")} <span>${escapeHTML(name)}</span></td>
            <td class="app__recent-note">${record.draftAt ? escapeHTML(t("Web.Start.Unsaved")) : ""}</td>
            <td class="ds-numeric app__recent-date">${escapeHTML(when(Math.max(record.openedAt, record.draftAt ?? 0)))}</td>
            <td class="app__recent-remove"><button class="ds-button ds-button--ghost ds-button--icon ds-button--xs" data-remove="${record.id}" aria-label="${escapeHTML(t("Web.Start.Remove"))}" title="${escapeHTML(t("Web.Start.Remove"))}">${icon("close")}</button></td>
          </tr>`;
          }).join("")}</tbody></table>`
        : `<p class="ds-caption">${escapeHTML(t("Web.Start.NoRecent"))}</p>`}
      </div>`;
    this.start.querySelector(".app__start-intro").textContent = t("Web.Start.Intro");
    this.start.querySelector('[data-start="new"]').addEventListener("click", () => this.newDocument());
    this.start.querySelector('[data-start="open"]').addEventListener("click", () => this.openPicked());
    for (const row of this.start.querySelectorAll("tr[data-id]")) {
      const record = recents.find((entry) => entry.id === row.dataset.id);
      row.addEventListener("click", (event) => {
        if (event.target.closest("[data-remove]")) return;
        this.openRecord(record);
      });
      row.addEventListener("keydown", (event) => event.key === "Enter" && this.openRecord(record));
    }
    for (const button of this.start.querySelectorAll("[data-remove]")) {
      button.addEventListener("click", async () => {
        await storage.removeRecord(button.dataset.remove);
        this.refreshRecents();
      });
    }
  }

  showDocument(record) {
    this.document = record;
    this.keptVersion = this.engine.state?.version;
    this.root.classList.remove("is-empty");
    this.toolbarOverflow.layout();
    this.start.hidden = true;
    this.banners.replaceChildren();
    this.findForm.hidden = true;
    this.notesSlide = null;
    this.updateTitle();
    this.updateStatus();
    this.updateNotes();
    storage.saveRecord({ ...record, openedAt: Date.now() });
    storage.persist();
    requestAnimationFrame(() => {
      this.canvas.element.focus();
      this.navigator.reveal();
    });
  }

  async flushAutosave() {
    clearTimeout(this.autosaveTimer);
    this.autosaveTimer = null;
    await this.autosave();
    if (!this.hasUnkeptChanges) return true;
    this.showMessage(t("Web.Error.Draft"), "error");
    return false;
  }

  /** Everything typed so far, with the engine. */
  async flushEdits() {
    if (!this.document) return;
    await this.canvas.endEditing();
    await this.flushNotes();
  }

  async newDocument() {
    await this.flushEdits();
    if (!(await this.flushAutosave())) return;
    const name = t("Web.Document.Untitled");
    const backdrop = this.sheet(`
      <form class="ds-sheet" role="dialog" aria-labelledby="design-title">
        <div class="ds-sheet__body">
          <h2 id="design-title" class="ds-sheet__title">${escapeHTML(t("Panel.Theme.Title"))}</h2>
          <select name="design" aria-labelledby="design-title">
            ${this.engine.info.designs.map(({ name }) => `<option>${escapeHTML(name)}</option>`).join("")}
          </select>
          <select name="size" aria-label="${escapeHTML(t("SlideSize.Standard"))}">
            <option value="wide">${escapeHTML(t("SlideSize.Widescreen"))}</option>
            <option value="standard">${escapeHTML(t("SlideSize.Standard"))}</option>
          </select>
        </div>
        <div class="ds-sheet__buttons">
          <button type="button" class="ds-button" data-cancel>${escapeHTML(t("Web.Common.Cancel"))}</button>
          <button type="submit" class="ds-button ds-button--primary">${escapeHTML(t("Menu.File.New"))}</button>
        </div>
      </form>`);
    backdrop.querySelector("form").addEventListener("submit", async (event) => {
      event.preventDefault();
      const values = new FormData(event.currentTarget);
      dismissSheet(backdrop);
      await this.engine.call("new", { name, design: values.get("design"), standard: values.get("size") === "standard" });
      this.showDocument({ id: crypto.randomUUID(), name, openedAt: Date.now() });
    });
  }

  /** Open…, or Open Keynote Package…, which asks for the package's folder. */
  async openPicked({ package: isPackage = false } = {}) {
    try {
      const file = isPackage ? await files.pickPackage() : await files.pickFile();
      if (file) await this.openFile(file);
    } catch (error) {
      this.showMessage(error.message, "error");
    }
  }

  /** @param {{ name: string, bytes: Uint8Array, handle?: FileSystemFileHandle }} file */
  async openFile(file, { draftOf = null } = {}) {
    await this.flushEdits();
    if (!(await this.flushAutosave())) return;
    let record;
    try {
      let password;
      if (file.bytes[0] === 0xd0 && file.bytes[1] === 0xcf && (await this.engine.call("protection", {}, file.bytes.slice())).password) {
        password = await this.requestPassword();
        if (password == null) return;
        file = { name: file.name.replace(/\.[^.]+$/, "") + " (2).pptx", bytes: file.bytes };
        draftOf = null;
      }
      const recents = await storage.recentDocuments();
      const existing = file.handle
        ? await (async () => {
          for (const record of recents) if (!record.draftAt && record.handle && (await record.handle.isSameEntry?.(file.handle))) return record;
          return null;
        })()
        : null;
      record = draftOf ?? existing ?? { id: crypto.randomUUID() };
      if (!(await this.flushAutosave())) return;
      await this.engine.call("open", { name: file.name, password, draft: Boolean(draftOf?.draftAt) }, file.bytes);
    } catch (error) {
      this.showMessage(t("Web.Error.Open", file.name, error.message), "error");
      if (!this.document) this.showStart();
      return;
    }
    this.showDocument({ ...record, name: file.name, handle: file.handle ?? record.handle, openedAt: Date.now() });
    this.showNotices();
    // A slide show file opens straight into playing, as PowerPoint opens one.
    if (/\.ppsx$/i.test(file.name)) this.showMessage(t("Web.Play.SlideShowFile"), "info", { action: { label: t("Toolbar.Play"), run: () => this.run("playFromStart") } });
  }

  async openRecord(record) {
    if (record.draftAt) {
      const bytes = await storage.readDraft(record.id);
      if (bytes) {
        await this.openFile({ name: record.draftName ?? record.name, bytes, handle: record.handle }, { draftOf: record });
        return;
      }
    }
    if (!record.handle) {
      this.showMessage(t("Web.Error.Missing", record.name), "error");
      return;
    }
    try {
      const file = await files.readHandle(record.handle);
      if (file) await this.openFile(file);
    } catch (error) {
      this.showMessage(t("Web.Error.Open", record.name, error.message), "error");
    }
  }

  /** File › Revert to Saved: the file as it was last saved, its changes and autosaved copy let go. */
  async revertToSaved() {
    const record = this.document;
    if (!record?.handle) return;
    const confirmed = await new Promise((resolve) => {
      const backdrop = this.sheet(`
        <div class="ds-sheet ds-alert" role="alertdialog" aria-labelledby="revert-title" aria-describedby="revert-message">
          <div class="ds-sheet__body"><div>
            <h2 class="ds-sheet__title" id="revert-title">${escapeHTML(t("Menu.File.RevertToSaved"))}</h2>
            <p class="ds-sheet__message" id="revert-message">${escapeHTML(t("Web.Revert.Message"))}</p>
          </div></div>
          <div class="ds-sheet__buttons">
            <button class="ds-button" type="button" data-cancel>${escapeHTML(t("Web.Common.Cancel"))}</button>
            <button class="ds-button ds-button--primary" type="button" data-revert>${escapeHTML(t("Menu.File.RevertToSaved"))}</button>
          </div>
        </div>`);
      backdrop.querySelector("[data-cancel]").addEventListener("click", () => resolve(false));
      backdrop.addEventListener("keydown", (event) => event.key === "Escape" && resolve(false));
      backdrop.querySelector("[data-revert]").addEventListener("click", () => {
        dismissSheet(backdrop);
        resolve(true);
      });
    });
    if (!confirmed || this.document !== record) return;
    let file;
    try {
      file = await files.readHandle(record.handle);
    } catch (error) {
      this.showMessage(t("Web.Error.Open", record.name, error.message), "error");
      return;
    }
    if (!file) return;
    // What would be autosaved is let go, not kept.
    clearTimeout(this.autosaveTimer);
    this.autosaveTimer = null;
    await this.canvas.endEditing({ commit: false });
    const saved = { ...record };
    delete saved.draftAt;
    delete saved.draftName;
    await this.openFile(file, { draftOf: saved });
    if (this.document !== record && this.document?.id === saved.id) await storage.removeDraft(saved.id);
  }

  /** File › Duplicate: a copy of the presentation as it is now, opened as a new, unsaved document. */
  async duplicateDocument() {
    if (!this.document) return;
    await this.flushEdits();
    if (!(await this.flushAutosave())) return;
    try {
      const { result, payload } = await this.engine.call("save", { keep: true, draft: true });
      const dot = result.fileName.lastIndexOf(".");
      const name = dot > 0 ? `${t("Web.Document.CopyName", result.fileName.slice(0, dot))}${result.fileName.slice(dot)}` : t("Web.Document.CopyName", result.fileName);
      const record = { id: crypto.randomUUID(), name, openedAt: Date.now() };
      if (!(await storage.writeDraft(record.id, payload))) throw new Error(t("Web.Error.Draft"));
      Object.assign(record, { draftAt: Date.now(), draftName: name });
      if (!(await storage.saveRecord(record))) throw new Error(t("Web.Error.Draft"));
      await this.openFile({ name, bytes: payload }, { draftOf: record });
    } catch (error) {
      this.showMessage(error.message, "error");
    }
  }

  async closeDocument() {
    await this.flushEdits();
    if (!(await this.flushAutosave())) return;
    this.showStart();
  }

  /** Changes neither saved nor autosaved yet. */
  get hasUnkeptChanges() {
    const state = this.engine.state;
    return Boolean(this.document && (state?.edited && state.version !== this.keptVersion));
  }

  scheduleAutosave() {
    if (!this.document) return;
    clearTimeout(this.autosaveTimer);
    this.autosaveTimer = setTimeout(() => {
      this.autosaveTimer = null;
      this.autosave();
    }, AUTOSAVE_DELAY);
  }

  enqueueWrite(write) {
    const record = this.document;
    const pending = (this.pendingWrite ?? Promise.resolve()).then(() => {
      if (this.document === record && record) return write(record);
    });
    this.pendingWrite = pending.catch(() => {});
    return pending;
  }

  autosave() {
    return this.enqueueWrite(() => this.writeDraft());
  }

  async writeDraft() {
    const record = this.document;
    if (!this.hasUnkeptChanges) return;
    try {
      const { result, payload } = await this.engine.call("save", { keep: true, draft: true });
      if (await storage.writeDraft(record.id, payload)) {
        record.draftAt = Date.now();
        record.draftName = result.fileName;
        if (await storage.saveRecord(record)) this.keptVersion = result.version;
      }
    } catch {
      // A failed autosave leaves the last one in place; saving will report errors.
    }
  }

  defaultFormat() {
    return this.engine.info?.saveFormats?.[0] ?? { key: "pptx", extension: "pptx", mime: "application/vnd.openxmlformats-officedocument.presentationml.presentation" };
  }

  formatLabel(key) {
    return t({ pptx: "Web.FileType.PowerPoint", pptm: "Web.FileType.PowerPointMacros", ppsx: "Web.FileType.SlideShow", key: "Web.Export.Keynote" }[key] ?? "Web.FileType.PowerPoint");
  }

  async sharePresentation() {
    if (!this.document || !navigator.share) return;
    try {
      await this.flushEdits();
      const format = this.defaultFormat();
      const { result, payload } = await this.engine.call("save", { format: format.key, author: readSetting("author", ""), keep: true });
      const file = new File([payload], result.fileName, { type: format.mime });
      const data = { files: [file], title: result.fileName };
      if (navigator.canShare && !navigator.canShare(data)) return files.download(payload, file.name, file.type);
      await navigator.share(data);
    } catch (error) {
      if (error.name !== "AbortError") this.showMessage(error.message, "error");
    }
  }

  save() {
    return this.enqueueWrite((record) => this.writeFile(record));
  }

  saveAs(format = this.defaultFormat()) {
    return this.enqueueWrite((record) => this.writeFile(record, format));
  }

  async writeFile(record, requested) {
    await this.flushEdits();
    const format = requested ?? this.defaultFormat();
    try {
      const { result, payload } = await this.engine.call("save", { format: format.key, author: readSetting("author", ""), keep: true });
      let target = record;
      if (requested || !record.handle || record.handle.name !== format.fileName) {
        target = await files.saveFileAs(payload, result.fileName, { ...format, description: this.formatLabel(format.key) });
        if (!target) return;
      } else if (!(await files.writeHandle(record.handle, payload))) return;
      if (this.document !== record || !(await this.engine.call("confirmSave", { ...result, name: target.name }))) return;
      record.name = target.name;
      record.handle = target.handle;
      await this.saved(record, result.version);
    } catch (error) {
      const copy = this.engine.info?.saveFormats?.find((item) => item.key === "pptx");
      if (format.key === "key" && copy && window.confirm(t("Keynote.Copy.Message"))) return this.writeFile(record, copy);
      this.showMessage(error.message, "error");
    }
  }

  /** Saves a copy in another format, leaving the open presentation as it is. */
  async exportAs(format) {
    if (!this.document) return;
    await this.flushEdits();
    try {
      const { result, payload } = await this.engine.call("save", { format: format.key, author: readSetting("author", ""), keep: true });
      await files.saveFileAs(payload, result.fileName, { ...format, description: this.formatLabel(format.key) });
    } catch (error) {
      this.showMessage(error.message, "error");
    }
  }

  async saved(record, version) {
    if (this.engine.state.version !== version) return;
    clearTimeout(this.autosaveTimer);
    this.autosaveTimer = null;
    await storage.removeDraft(record.id);
    delete record.draftAt;
    delete record.draftName;
    await storage.saveRecord({ ...record, openedAt: Date.now() });
    this.keptVersion = version;
    if (this.engine.state.version !== version) return;
    this.updateTitle();
    this.showMessage(t("Web.Document.SavedAs", record.name), "success");
  }

  async renameDocument() {
    const record = this.document;
    if (!record) return;
    const name = await this.askText(t("Web.Document.RenamePrompt"), record.name, t("Menu.File.Rename").replace("…", ""));
    if (!name || name === record.name) return;
    await this.engine.call("rename", { name });
    record.name = name;
    if (record.handle?.move) {
      try {
        await record.handle.move(name);
      } catch {
        // The file keeps its name on disk; the next save asks where.
        delete record.handle;
      }
    }
    await storage.saveRecord(record);
    this.updateTitle();
  }
}

async function narrationFile(clip) {
  const data = await clip.arrayBuffer();
  if (clip.type.startsWith("audio/mp4")) return { bytes: new Uint8Array(data), ext: "m4a" };
  const context = new AudioContext();
  try {
    const buffer = await context.decodeAudioData(data);
    const samples = buffer.getChannelData(0);
    const bytes = new Uint8Array(44 + samples.length * 2);
    const view = new DataView(bytes.buffer);
    const tag = (offset, value) => bytes.set(new TextEncoder().encode(value), offset);
    tag(0, "RIFF");
    view.setUint32(4, bytes.length - 8, true);
    tag(8, "WAVEfmt ");
    view.setUint32(16, 16, true);
    view.setUint16(20, 1, true);
    view.setUint16(22, 1, true);
    view.setUint32(24, buffer.sampleRate, true);
    view.setUint32(28, buffer.sampleRate * 2, true);
    view.setUint16(32, 2, true);
    view.setUint16(34, 16, true);
    tag(36, "data");
    view.setUint32(40, bytes.length - 44, true);
    for (let i = 0; i < samples.length; i++) view.setInt16(44 + i * 2, Math.max(-1, Math.min(samples[i], 1)) * 32767, true);
    return { bytes, ext: "wav" };
  } finally { await context.close(); }
}
