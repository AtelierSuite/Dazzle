// Playing the presentation.
//
// With a second display, the slideshow plays as Keynote and PowerPoint play
// it: the audience sees the slide in a window of its own on the other display,
// filling it, and this window becomes the presenter view, with the current and
// next slides, the notes and the time. The two are linked: this window runs
// the show and tells the audience window what to draw (audience.html), and the
// audience window hands back the keys and clicks it receives, so a clicker
// aimed at either works. Closing either ends the show.
//
// The audience window is placed on the other display with the Window
// Management API (Chrome and Edge, once allowed), and opened with the
// `fullscreen` window feature where the browser has it. Where it doesn't, the
// window covers the other display, and the presenter view's Fill Screen button
// hands it the right to go full screen (capability delegation); failing that,
// a click on the audience window does it. With one display, or no popups, the
// slideshow plays full screen in this window instead.
//
// The show steps through slides and their animations as PresentationSession
// does on Apple platforms, asking the engine for each moment of an animation,
// and moves onto each slide with its transition (transition.js).

import { SlideDrawer, applyFrame } from "./slide.js";
import { TransitionPlayer, prefersReducedMotion } from "./transition.js";

const AUDIENCE_NAME = "dazzle-audience";

/** Where the other display is, if the browser can say and the user lets it. */
async function otherScreen({ ask }) {
  if (!("getScreenDetails" in window)) return null;
  try {
    const status = await navigator.permissions?.query({ name: "window-management" }).catch(() => null);
    if (status?.state === "denied") return null;
    if (status?.state !== "granted" && !ask) return null;
    const details = await window.getScreenDetails();
    const current = details.currentScreen;
    return details.screens.find((screen) => screen !== current && !screen.isInternal)
      ?? details.screens.find((screen) => screen !== current) ?? null;
  } catch {
    return null;
  }
}

/** Whether this device seems to have more than one display. */
export function hasSecondDisplay() {
  return Boolean(window.screen?.isExtended);
}


/**
 * Shows a link's ScreenTip when the pointer rests on it, after a delay like a
 * macOS help tag, in the slideshow's own windows.
 * @param {HTMLElement} area
 */
export function showLinkTips(area) {
  let tip = null;
  let timer = null;
  const hide = () => {
    clearTimeout(timer);
    tip?.remove();
    tip = null;
  };
  area.addEventListener("pointermove", (event) => {
    const element = event.target.closest?.("[data-link]");
    const text = element ? JSON.parse(element.dataset.link).tooltip : null;
    if (tip && tip.textContent === text) return;
    hide();
    if (!text) return;
    const { clientX: x, clientY: y } = event;
    timer = setTimeout(() => {
      tip = document.createElement("span");
      tip.className = "ds-tooltip slideshow__link-tip";
      tip.setAttribute("role", "tooltip");
      tip.textContent = text;
      // Inside the show's own view, so it goes when the show ends.
      (area.closest(".slideshow, .presenter") ?? document.body).append(tip);
      const width = tip.offsetWidth;
      tip.style.left = `${Math.max(0, Math.min(x, window.innerWidth - width))}px`;
      tip.style.top = `${y + 20}px`;
    }, 600);
  });
  area.addEventListener("pointerleave", hide);
  area.addEventListener("pointerdown", hide);
}

export class Slideshow extends EventTarget {
  /**
   * @param {HTMLElement} root the window, which the presenter view or the slide covers
   * @param {import("./engine-client.js").EngineClient} engine
   * @param {import("./slide.js").MediaStore} media
   * @param {{ t: Function, language: string }} strings
   */
  constructor(root, engine, media, { t, language }) {
    super();
    this.root = root;
    this.engine = engine;
    this.media = media;
    this.t = t;
    this.language = language;
    this.drawer = new SlideDrawer(media);
    this.active = false;
    this.onMessage = (event) => this.received(event);
    this.onKey = (event) => this.key(event);
  }

  // MARK: - Starting and stopping

  /**
   * Starts the show at `slideID`, or the first slide that shows. `presenter`
   * asks for the audience window and presenter view; without it, or when the
   * window can't open, the show plays full screen here.
   */
  async start(slideID, { presenter = hasSecondDisplay(), customShow = null, rehearse = false } = {}) {
    if (this.active) return;
    const state = this.engine.state;
    const slides = state.slides;
    // Hidden slides are left out, unless every slide is; a custom show plays its own.
    await this.engine.call("beginShow");
    this.order = await this.engine.call("slideshowOrder", customShow != null ? { customShow } : {});
    if (!this.order.length) this.order = slides.map((slide) => slide.id);
    const startIndex = slides.findIndex((slide) => slide.id === slideID);
    this.position = customShow != null ? 0 : Math.max(this.order.findIndex((id) => slides.findIndex((slide) => slide.id === id) >= startIndex), 0);
    // Where to come back to as each custom show a link started ends, the latest last.
    this.returnPoints = [];
    // How the presentation asks to be played: a kiosk show moves on only by its timings and links.
    this.settings = { ...(this.engine.info?.show ?? {}) };
    this.tool = null;
    this.timings = rehearse ? {} : null;
    this.recording = null;
    if (rehearse) Object.assign(this.settings, { kiosk: false, timings: false });
    this.startingOrder = [...this.order];
    this.active = true;
    this.blanked = false;
    /** Zooms followed that come back to their slide, the latest last. */
    this.zoomReturns = [];
    this.startedAt = Date.now();
    this.timelines = new Map();

    let audience = null;
    if (presenter) {
      // Opened before anything is awaited, while the click that started the show still counts.
      const placement = await this.placement();
      audience = this.openAudience(placement);
    }
    if (audience) {
      this.audience = audience;
      this.mode = "presenter";
      this.buildPresenter();
    } else {
      this.mode = "single";
      this.buildSingle();
    }
    window.addEventListener("message", this.onMessage);
    window.addEventListener("keydown", this.onKey, true);
    this.unloading = () => this.audience?.close();
    window.addEventListener("pagehide", this.unloading);
    this.watchAudience();
    await this.showSlide({ fullyBuilt: false, sound: true });
    this.noteActivity();
    this.dispatchEvent(new CustomEvent("start"));
  }

  /** The other display's bounds, if the permission to see displays is already given. */
  async placement() {
    // Only asks when already allowed: a prompt would outlast the click, and the window couldn't open.
    const screen = await otherScreen({ ask: false });
    if (!screen) return null;
    return { left: screen.availLeft ?? screen.left, top: screen.availTop ?? screen.top, width: screen.availWidth ?? screen.width, height: screen.availHeight ?? screen.height };
  }

  openAudience(placement) {
    const url = new URL("audience.html", document.baseURI);
    url.searchParams.set("lang", this.language);
    const features = ["popup"];
    if (placement) {
      features.push(`left=${placement.left}`, `top=${placement.top}`, `width=${placement.width}`, `height=${placement.height}`, "fullscreen");
    } else {
      const width = Math.round(screen.availWidth * 0.6);
      features.push(`width=${width}`, `height=${Math.round((width * 9) / 16)}`);
    }
    let opened = null;
    try {
      opened = window.open(url, AUDIENCE_NAME, features.join(","));
    } catch {
      opened = null;
    }
    this.placed = Boolean(placement);
    return opened;
  }

  /** Ends the show, closing the audience window and going back to editing. */
  record(id) {
    if (!this.timings) return;
    const now = performance.now();
    if (this.recording) this.timings[this.recording.id] = (now - this.recording.start) / 1000;
    this.recording = id ? { id, start: now } : null;
  }

  end() {
    clearTimeout(this.restartTimer);
    if (!this.active) return;
    this.record(null);
    this.active = false;
    this.macroDialog?.close();
    this.setCamera(false);
    this.transitions?.finish();
    this.animationRun = null;
    cancelAnimationFrame(this.animationFrame);
    clearTimeout(this.advanceTimer);
    clearInterval(this.clockTimer);
    clearInterval(this.audienceTimer);
    window.removeEventListener("message", this.onMessage);
    window.removeEventListener("keydown", this.onKey, true);
    window.removeEventListener("pagehide", this.unloading);
    try {
      this.post({ type: "end" });
      this.audience?.close();
    } catch {
      // Already gone.
    }
    this.audience = null;
    this.stopMedia();
    this.stopTransitionSound();
    if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
    this.view?.remove();
    this.view = null;
    const last = this.order[this.position];
    this.dispatchEvent(new CustomEvent("end", { detail: last }));
  }

  /** Notices the audience window closing, which ends the show. */
  watchAudience() {
    clearInterval(this.audienceTimer);
    if (!this.audience) return;
    this.audienceTimer = setInterval(() => {
      if (this.audience?.closed) this.end();
    }, 500);
  }

  // MARK: - Moving

  get slideID() {
    return this.order[this.position];
  }

  async timeline(id = this.slideID) {
    if (!this.timelines.has(id)) this.timelines.set(id, await this.engine.call("timeline", { slide: id, playing: true }));
    return this.timelines.get(id);
  }

  /** Someone touched the show: a kiosk show waits that much longer before starting over. */
  noteActivity() {
    clearTimeout(this.restartTimer);
    if (!this.active || !this.settings.kiosk) return;
    this.restartTimer = setTimeout(async () => {
      if (!this.active) return;
      this.returnPoints = [];
      this.zoomReturns = [];
      this.order = [...this.startingOrder];
      this.setBlank(false, { quiet: true });
      const moving = this.position !== 0;
      this.position = 0;
      await this.showSlide({ fullyBuilt: false, transition: moving });
      this.noteActivity();
    }, Math.max(this.settings.restart ?? 300, 1) * 1000);
  }

  /** Whether taps and keys move the show on: not at a kiosk. */
  get isManual() {
    this.noteActivity();
    return !this.settings.kiosk;
  }

  /** Plays the slide's next animation step, or with none left, moves on. */
  async next() {
    if (!this.active) return;
    // A click while the slide arrives finishes its arrival.
    if (this.transitions?.isPlaying) return this.finishTransition();
    if (this.blanked) return this.setBlank(false);
    const timeline = await this.timeline();
    if (this.builds < timeline.steps) {
      this.builds += 1;
      this.buildStartedAt = performance.now();
      this.playStepMedia(timeline, this.builds - 1);
      this.animate();
      this.updatePresenter();
      return;
    }
    const back = this.zoomReturns.at(-1);
    if (back && this.slideID === back.last) {
      // The zoom's slides are done: back out to the slide it is on.
      this.zoomReturns.pop();
      let index = this.order.indexOf(back.parent);
      if (index < 0) {
        this.order.splice(this.position + 1, 0, back.parent);
        index = this.position + 1;
      }
      this.position = index;
      // Hidden slides put into the show for the zoom are taken out again.
      for (const id of back.added) {
        const at = this.order.indexOf(id);
        if (id === back.parent || at < 0) continue;
        this.order.splice(at, 1);
        if (at < this.position) this.position -= 1;
      }
      const zoom = back.dur == null ? null : { frame: back.frame, dur: back.dur, returning: true };
      return this.showSlide({ fullyBuilt: true, transition: true, zoom });
    }
    let fullyBuilt = false;
    if (this.position < this.order.length - 1) {
      this.position += 1;
    } else if (this.returnPoints.length) {
      // A custom show played from a link comes back to the link's slide, as it was left.
      ({ order: this.order, position: this.position } = this.returnPoints.pop());
      fullyBuilt = true;
    } else if (timeline.loop && !this.timings) {
      this.position = 0;
    } else {
      // Moving on from the last slide ends the show, as in Keynote.
      return this.end();
    }
    await this.showSlide({ fullyBuilt, transition: true });
  }

  /** Takes back the last animation step, or with none played, goes back a slide. */
  async previous() {
    if (!this.active) return;
    // Going back is straight back, without a transition.
    if (this.transitions?.isPlaying) this.finishTransition();
    this.setBlank(false, { quiet: true });
    const timeline = await this.timeline();
    if (this.settings.animations !== false && this.builds > timeline.initial) {
      // Back to how the slide looked before the step, without playing it backwards.
      this.builds -= 1;
      this.buildStartedAt = -Infinity;
      await this.drawFrame();
      this.updatePresenter();
      return;
    }
    if (this.position === 0) return;
    this.position -= 1;
    // Going back finds a slide as it was left: every animation played.
    await this.showSlide({ fullyBuilt: true });
  }

  async go(index) {
    if (!this.active || index < 0 || index >= this.order.length) return;
    const moving = index !== this.position;
    this.position = index;
    this.setBlank(false, { quiet: true });
    await this.showSlide({ fullyBuilt: false, transition: moving });
  }

  async goToSlide(id) {
    let index = this.order.indexOf(id);
    if (index < 0) {
      // A hidden slide shows when a link leads to it.
      this.order.splice(this.position + 1, 0, id);
      index = this.position + 1;
    }
    await this.go(index);
  }

  /**
   * Flies into a zoom's slide or section, showing slides that are hidden as
   * a link to them does, and remembers to come back if the zoom says to.
   */
  async followZoom(zoom, frame = null) {
    const state = this.engine.state;
    let targets = zoom.slide ? [zoom.slide] : [];
    if (zoom.section) {
      const all = state.sections?.find((section) => section.id === zoom.section)?.slides ?? [];
      const visible = all.filter((id) => !state.slides.find((slide) => slide.id === id)?.hidden);
      targets = visible.length ? visible : all;
    }
    if (!targets.length) return;
    let insertion = this.position + 1;
    const added = [];
    for (const id of targets) {
      const existing = this.order.indexOf(id);
      if (existing >= 0) {
        insertion = existing + 1;
      } else {
        this.order.splice(insertion, 0, id);
        added.push(id);
        insertion += 1;
      }
    }
    const size = this.engine.info?.size ?? { w: 960, h: 540 };
    const place = frame ?? [size.w / 4, size.h / 4, size.w / 2, size.h / 2];
    if (zoom.returns) this.zoomReturns.push({ parent: this.slideID, last: targets.at(-1), frame: place, dur: zoom.dur, added });
    this.position = this.order.indexOf(targets[0]);
    this.setBlank(false, { quiet: true });
    await this.showSlide({ fullyBuilt: false, transition: true, zoom: zoom.dur == null ? null : { frame: place, dur: zoom.dur } });
  }

  /** Plays a custom show from its start, coming back afterwards when `returns`. */
  async playCustomShow(id, returns) {
    const order = await this.engine.call("slideshowOrder", { customShow: id });
    const show = (this.engine.info?.customShows ?? []).find((entry) => entry.id === id);
    if (!this.active || !show?.slides.length || !order.length) return;
    if (returns) this.returnPoints.push({ order: this.order, position: this.position });
    this.order = order;
    this.position = 0;
    this.setBlank(false, { quiet: true });
    await this.showSlide({ fullyBuilt: false, transition: true });
  }

  setBlank(on, { quiet = false } = {}) {
    const resume = this.blanked && !on && !quiet;
    this.blanked = on;
    if (on) {
      clearTimeout(this.advanceTimer);
      this.setCamera(false);
    }
    if (resume && this.timelines.has(this.slideID)) this.scheduleAdvance(this.timelines.get(this.slideID));
    this.post({ type: "blank", on });
    this.view?.classList.toggle("is-blanked", on);
    if (!quiet) this.updatePresenter();
  }

  /**
   * Draws the slide now showing, its first animations beginning once its
   * transition, if it plays one, has brought it on.
   */
  async showSlide({ fullyBuilt, transition: withTransition = false, zoom = null, sound = withTransition && !zoom }) {
    this.animationRun = null;
    const id = this.slideID;
    this.record(id);
    // How far through its animations the slide being left is, for a Morph.
    const leftAt = this.builds;
    const timeline = await this.timeline(id);
    // Without animations, every slide shows as it ends up.
    const built = fullyBuilt || this.settings.animations === false;
    this.clicks = new Map();
    this.visibility = {};
    this.builds = built ? timeline.steps : timeline.initial;
    this.buildStartedAt = built ? -Infinity : performance.now();
    this.stopMedia();
    if (sound) this.playTransitionSound(timeline.sound);
    const scene = await this.engine.call("scene", { slide: id, playing: true, playback: this.settings.animations !== false });
    if (id !== this.slideID) return;
    const transition = withTransition && this.scene && (zoom || timeline.transition > 0)
      ? await this.engine.call("transition", {
        slide: id, playing: true, reduceMotion: prefersReducedMotion(), seed: this.position, from: this.sceneID, fromBegun: leftAt, zoom,
      })
      : null;
    if (id !== this.slideID) return;
    this.scene = scene;
    this.sceneID = id;
    const frame = await this.frame(0);
    if (id !== this.slideID) return;
    // To the audience: the slide, the pictures and movies on it, and how it starts.
    const media = {};
    for (const path of sceneMedia(scene)) media[path] = await this.media.blob(path);
    if (id !== this.slideID) return;
    const arriving = transition ? transition.duration * 1000 : 0;
    this.transitionEndsAt = performance.now() + arriving;
    if (!fullyBuilt) this.buildStartedAt = performance.now() + arriving;
    const label = this.slideLabel(id);
    this.post({ type: "show", scene, frame, media, transition, label, number: this.position + 1, count: this.order.length });
    this.drawLocal(scene, frame, transition);
    this.placeCamera();
    this.announce(label);
    await this.drawNext();
    this.updatePresenter();
    if (!fullyBuilt) {
      this.playOpeningMedia(timeline, scene);
      this.animate();
    }
    this.scheduleAdvance(timeline);
  }

  /** What assistive technology calls a slide: its title, as on the Mac. */
  slideLabel(id) {
    const title = this.engine.state?.slides.find((slide) => slide.id === id)?.title?.trim();
    return title || this.t("Slide.Untitled");
  }

  /** Names the slide now showing on this window's stage, and says it aloud to a screen reader. */
  announce(label) {
    if (!this.stage) return;
    this.stage.setAttribute("role", "group");
    this.stage.setAttribute("aria-label", label);
    if (!this.announcer) {
      this.announcer = document.createElement("p");
      this.announcer.className = "ds-visually-hidden";
      this.announcer.setAttribute("aria-live", "polite");
    }
    if (!this.announcer.isConnected) this.view?.append(this.announcer);
    this.announcer.textContent = label;
  }

  /** The engine's AnimationFrame `elapsed` seconds into the latest step. */
  frame(elapsed) {
    const clicks = Array.from(this.clicks?.values() ?? [], ({ key, count, start }) => ({ key, count, elapsed: (performance.now() - start) / 1000 }));
    return this.engine.call("frame", { slide: this.slideID, playing: true, begun: this.builds, elapsed, clicks, visibility: this.visibility, animations: this.settings.animations !== false });
  }

  /** Runs the step now playing, a frame at a time, until it settles. */
  animate() {
    cancelAnimationFrame(this.animationFrame);
    const slide = this.slideID;
    const run = this.animationRun = Symbol();
    const tick = async () => {
      if (!this.active || slide !== this.slideID || run !== this.animationRun) return;
      const timeline = await this.timeline();
      if (run !== this.animationRun) return;
      const requested = performance.now();
      const elapsed = (requested - this.buildStartedAt) / 1000;
      const duration = this.builds > 0 ? timeline.durations[this.builds - 1] : 0;
      await this.drawFrame(elapsed);
      if (run !== this.animationRun) return;
      // Steps that repeat until the next tap (duration -1) keep going.
      const running = Array.from(this.clicks.values()).some(({ end }) => end > requested);
      if (running || duration < 0 || elapsed <= duration + 0.05) this.animationFrame = requestAnimationFrame(tick);
      else this.scheduleAdvance(timeline);
    };
    this.animationFrame = requestAnimationFrame(tick);
  }

  async drawFrame(elapsed = (performance.now() - this.buildStartedAt) / 1000) {
    const slide = this.slideID;
    const run = this.animationRun;
    const frame = await this.frame(Number.isFinite(elapsed) ? elapsed : 1e6);
    if (!this.active || run !== this.animationRun || slide !== this.slideID) return;
    this.post({ type: "frame", frame });
    if (this.current) applyFrame(this.current, frame);
  }

  /** Moves on by itself after the slide's time, once its transition and running animations have settled. */
  scheduleAdvance(timeline) {
    clearTimeout(this.advanceTimer);
    if (!this.active || this.blanked || timeline.after == null || this.builds < timeline.steps || this.settings.timings === false) return;
    let settling = Math.max(((this.transitionEndsAt ?? 0) - performance.now()) / 1000, 0);
    if (this.builds > 0) {
      const duration = timeline.durations[this.builds - 1];
      // A step that repeats until the next tap never settles: the show waits for the tap.
      if (duration < 0) return;
      settling = Math.max(duration - (performance.now() - this.buildStartedAt) / 1000, settling);
    }
    const slide = this.slideID;
    const builds = this.builds;
    this.advanceTimer = setTimeout(() => {
      if (this.active && slide === this.slideID && builds === this.builds && !this.blanked) this.next();
    }, (Math.max(timeline.after, 0.1) + settling) * 1000);
  }

  /** Ends the transition playing now, here and in the audience's window, and starts the slide. */
  async finishTransition() {
    this.transitions?.finish();
    this.post({ type: "transitionEnd" });
    const now = performance.now();
    this.transitionEndsAt = now;
    if (this.buildStartedAt > now) this.buildStartedAt = now;
    this.scheduleAdvance(await this.timeline());
  }

  // MARK: - Media

  /**
   * Starts the sound a slide's transition plays, in place of the one playing,
   * or stops that one. A looping sound plays on across slides until then.
   */
  async playTransitionSound(sound) {
    if (!sound) return;
    this.stopTransitionSound();
    if (sound.stop || !sound.path) return;
    const token = this.transitionSoundToken;
    const url = await this.media.url(sound.path);
    if (!url || !this.active || token !== this.transitionSoundToken) return;
    const player = new Audio(url);
    player.loop = Boolean(sound.loop);
    this.transitionSound = player;
    player.play().catch(() => {});
  }

  stopTransitionSound() {
    this.transitionSoundToken = (this.transitionSoundToken ?? 0) + 1;
    this.transitionSound?.pause();
    this.transitionSound = null;
  }

  playStepMedia(timeline, step) {
    const commands = timeline.commands?.[step];
    if (!commands) {
      for (const id of timeline.media?.[step] ?? []) this.playMedia(id, "play");
      return;
    }
    this.mediaTimers ??= new Map();
    for (const { id, key, action, delay, position, path, volume } of commands) {
      const play = () => action === "sound" ? this.playSound(path, volume) : this.playMedia(id, action, position);
      clearTimeout(this.mediaTimers.get(key));
      this.mediaTimers.delete(key);
      if (delay > 0) {
        this.mediaTimers.set(key, setTimeout(() => {
          this.mediaTimers.delete(key);
          play();
        }, delay * 1000));
      } else play();
    }
  }

  /**
   * Starts what plays as the slide appears, once each: a movie that starts by
   * itself is usually also played by the slide's first step.
   */
  playOpeningMedia(timeline, scene) {
    const automatic = new Set();
    const muted = new Set();
    for (const node of scene.players ?? scene.shapes) {
      if (node.media?.narration && this.settings.narration === false) muted.add(node.id);
      else if (node.media?.auto) automatic.add(node.id);
    }
    this.mutedNarration = muted;
    for (const id of automatic) this.playMedia(id, "play");
    for (let step = 0; step < this.builds; step++) {
      const commands = timeline.commands?.[step]?.filter(({ id, action, delay, position }) =>
        !muted.has(id) && (action !== "play" || delay > 0 || position > 0 || !automatic.has(id)));
      if (commands) this.playStepMedia({ commands: [commands] }, 0);
      else for (const id of timeline.media?.[step] ?? []) if (!muted.has(id) && !automatic.has(id)) this.playMedia(id, "play");
    }
  }

  /** `action` is "play" for a step or the slide starting it, "toggle" for a tap on it. */
  playMedia(id, action = "toggle", position = 0) {
    if (this.mutedNarration?.has(id)) return;
    this.post({ type: "media", id, action, position });
    if (this.mode === "single") toggleMedia(this.current, id, this.media, action, position);
  }

  async playSound(path, volume) {
    this.sounds ??= new Set();
    const playing = this.sounds;
    const url = await this.media.url(path);
    if (!url || playing !== this.sounds || playing.size >= 32) return;
    const player = new Audio(url);
    player.volume = Math.min(1, Math.max(0, volume ?? 1));
    playing.add(player);
    const finished = () => playing.delete(player);
    player.addEventListener("ended", finished, { once: true });
    player.addEventListener("error", finished, { once: true });
    player.play().catch(finished);
  }

  stopMedia() {
    for (const sound of this.sounds ?? []) sound.pause();
    this.sounds = null;
    for (const timer of this.mediaTimers?.values() ?? []) clearTimeout(timer);
    this.mediaTimers?.clear();
    this.post({ type: "media", action: "stop" });
    for (const video of this.view?.querySelectorAll(".slideshow__media") ?? []) video.remove();
    this.playing = new Set();
    this.mutedNarration = null;
  }

  /**
   * A play button over each paused video or sound on the presenter's slide,
   * as on the Mac, for the presenter to click: the movies play in the audience's window.
   */
  drawMediaButtons() {
    const layer = this.mediaButtons;
    if (!layer) return;
    layer.replaceChildren();
    if (!this.current || this.transitions?.isPlaying) return;
    const origin = layer.getBoundingClientRect();
    for (const element of this.current.querySelectorAll("[data-media]")) {
      const info = JSON.parse(element.dataset.media);
      const id = element.closest(".shape")?.dataset.id;
      if (!id || info.hide || this.playing?.has(id)) continue;
      const rect = element.getBoundingClientRect();
      if (!rect.width || !rect.height) continue;
      const side = Math.min(Math.max(Math.min(rect.width, rect.height) * 0.3, 24), 64);
      const button = document.createElement("button");
      button.type = "button";
      button.className = "presenter__media-button";
      button.setAttribute("aria-label", `${this.t("Toolbar.Play")}: ${element.closest(".shape")?.getAttribute("aria-label") || ""}`.replace(/: $/, ""));
      Object.assign(button.style, {
        left: `${rect.left - origin.left + rect.width / 2 - side / 2}px`, top: `${rect.top - origin.top + rect.height / 2 - side / 2}px`,
        width: `${side}px`, height: `${side}px`,
      });
      // A play triangle for a movie; a speaker for a sound.
      const glyph = info.kind === "audio"
        ? '<path d="M7 10h3l4-3.5v11L10 14H7z" fill="#fff"/><path d="M16.5 9a4 4 0 0 1 0 6" fill="none" stroke="#fff" stroke-width="1.6" stroke-linecap="round"/>'
        : '<path d="M9.5 7.5v9l7.5-4.5z" fill="#fff"/>';
      button.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="12" fill="rgba(0,0,0,0.45)"/>${glyph}</svg>`;
      button.addEventListener("click", (event) => {
        event.stopPropagation();
        this.playMedia(id);
      });
      layer.append(button);
    }
  }

  // MARK: - Input

  key(event) {
    if (!this.active || this.macroDialog) return;
    if (event.target.closest?.(".presenter__notes textarea")) return;
    if (event.metaKey || event.ctrlKey || event.altKey) return;
    // Q on its own ends the show; with a modifier it is the browser's.
    if ((event.key === "q" || event.key === "Q") && (event.metaKey || event.ctrlKey || event.altKey)) return;
    this.handleKey(event.key, event.shiftKey);
    if (["ArrowRight", "ArrowDown", "PageDown", " ", "Enter", "n", "N", "ArrowLeft", "ArrowUp", "PageUp", "Backspace", "p", "P",
      "Escape", "q", "Q", "b", "B", ".", "w", "W", ",", "Home", "End"].includes(event.key)) {
      event.preventDefault();
      event.stopPropagation();
    }
  }

  placeCamera() {
    const video = this.camera;
    if (!video?.parentElement) return;
    const { clientWidth: w, clientHeight: h } = video.parentElement;
    const box = this.scene?.camera;
    const scale = box ? Math.min(w / this.scene.w, h / this.scene.h) : 1;
    const width = box ? box.w * scale : w * 0.23;
    const height = box ? box.h * scale : width / 1.5;
    const x = box ? (w - this.scene.w * scale) / 2 + box.x * scale : w * 0.98 - width;
    const y = box ? (h - this.scene.h * scale) / 2 + box.y * scale : h * 0.97 - height;
    Object.assign(video.style, { left: x + "px", top: y + "px", width: width + "px", height: height + "px", borderRadius: box ? "0" : "12px" });
  }

  setCamera(on) {
    this.cameraObserver?.disconnect();
    this.camera?.srcObject?.getTracks().forEach((track) => track.stop());
    this.camera?.remove();
    this.camera = null;
    if (!on || this.blanked || !this.active) return;
    const video = document.createElement("video");
    this.camera = video;
    video.muted = video.playsInline = video.autoplay = true;
    video.style.cssText = "position:absolute;right:2%;bottom:3%;width:23%;aspect-ratio:1.5;object-fit:cover;border-radius:12px;pointer-events:none;z-index:10";
    const target = this.audience?.document.querySelector(".audience__stage")?.parentElement ?? this.view;
    target.append(video);
    this.cameraObserver = new ResizeObserver(() => this.placeCamera());
    this.cameraObserver.observe(target);
    this.placeCamera();
    navigator.mediaDevices?.getUserMedia({ video: { facingMode: "user" }, audio: false }).then((stream) => {
      if (this.camera === video && this.active) video.srcObject = stream;
      else stream.getTracks().forEach((track) => track.stop());
    }).catch(() => { if (this.camera === video) this.setCamera(false); });
  }

  handleKey(key, shift = false) {
    // At a kiosk only Escape and Q do anything: the show moves on by itself.
    const ends = key === "Escape" || key === "q" || key === "Q";
    if (!ends && !this.isManual) return;
    switch (key) {
      case "c": case "C": return this.setCamera(!this.camera);
      case "l": case "L": return this.toggleTool("laser");
      case "d": case "D": return this.toggleTool("pen");
      case "e": case "E": return this.toggleTool("clear");
      case "ArrowRight": case "ArrowDown": case "PageDown": case " ": case "Enter": case "n": case "N":
        if (shift && key === " ") this.previous();
        else this.next();
        break;
      case "ArrowLeft": case "ArrowUp": case "PageUp": case "Backspace": case "p": case "P":
        this.previous();
        break;
      case "Home":
        this.go(0);
        break;
      case "End":
        this.go(this.order.length - 1);
        break;
      case "b": case "B": case ".": case "w": case "W": case ",":
        this.setBlank(!this.blanked);
        break;
      case "Escape": case "q": case "Q":
        this.end();
        break;
      default:
        break;
    }
  }

  received(event) {
    if (event.origin !== location.origin || event.source !== this.audience) return;
    const message = event.data ?? {};
    switch (message.type) {
      case "ready":
        // The audience window has loaded: send it the fonts and the slide.
        this.sendFonts();
        this.resend();
        break;
      case "key":
        this.handleKey(message.key, message.shift);
        break;
      case "click":
        this.clicked(message);
        break;
      case "mediaState":
        this.playing = new Set(message.playing ?? []);
        this.drawMediaButtons();
        break;
      case "fullscreen":
        this.audienceFullscreen = message.on;
        this.updatePresenter();
        break;
      case "closed":
        this.end();
        break;
      default:
        break;
    }
  }

  /** A click on the slide: a link or movie on it, or else the next step if the slide moves on by clicking. */
  async clicked({ link, media, shape }) {
    if (this.tool) return;
    if (media) {
      this.playMedia(media);
      return;
    }
    if (shape && this.settings.animations !== false) {
      const slide = this.slideID;
      const target = (await this.timeline()).clickTargets?.findLast(({ id, members }) => id === shape || members?.includes(shape));
      if (slide !== this.slideID) return;
      if (target?.durations.length) {
        const index = (this.clicks.get(target.id)?.count ?? 0) % target.durations.length;
        const start = performance.now();
        const duration = target.durations[index];
        for (const { key, initial, action } of target.visibility ?? []) {
          this.visibility[key] = action === "toggle" ? !(this.visibility[key] ?? initial) : action === "show";
        }
        if (target.macro && !(target.visibility?.length)) {
          await this.runMacro(target.macro, target.key);
          return;
        }
        this.playStepMedia(target, index);
        this.clicks.set(target.id, { key: target.key, count: index + 1, start, end: duration < 0 ? Infinity : start + duration * 1000 + 50 });
        this.animate();
        return;
      }
    }
    if (link) {
      this.follow(link);
      return;
    }
    if (!this.isManual) return;
    const timeline = await this.timeline();
    if (this.timings || this.builds < timeline.steps || timeline.onClick) this.next();
  }

  /** Runs a button's macro, asking what it asks, then shows the slide as the macro left it. */
  async runMacro(name, shape) {
    if (this.macroRunning) return;
    this.macroRunning = true;
    this.noteActivity();
    const slide = this.slideID;
    try {
      let outcome = await this.engine.call("runMacro", { name, slide, shape, visibility: this.visibility, playing: true });
      while (outcome?.prompt) {
        const answer = await this.askForMacro(outcome.prompt);
        if (!answer || !this.active) return;
        this.noteActivity();
        outcome = await this.engine.call("answerMacro", { ...answer, playing: true });
      }
      if (!this.active || !outcome) return;
      if (outcome.failure) {
        await this.askForMacro({ title: outcome.title, text: outcome.failure, buttons: [{ id: 1, title: this.t("Common.OK") }] });
        return;
      }
      if (outcome.modified) this.timelines.clear();
      if (slide !== this.slideID) return;
      Object.assign(this.visibility, outcome.visibility);
      if (outcome.navigation) {
        this.follow(outcome.navigation);
      } else if (outcome.modified) {
        await this.redrawSlide();
      }
    } finally {
      this.macroRunning = false;
    }
  }

  /** Draws the slide again where it is, after a macro changed it. */
  async redrawSlide() {
    const id = this.slideID;
    const scene = await this.engine.call("scene", { slide: id, playing: true, playback: true });
    if (!this.active || id !== this.slideID) return;
    this.scene = scene;
    const elapsed = (performance.now() - this.buildStartedAt) / 1000;
    const frame = await this.frame(Number.isFinite(elapsed) ? elapsed : 1e6);
    if (!this.active || id !== this.slideID) return;
    this.drawLocal(scene, frame, null);
    this.placeCamera();
    await this.resend();
    await this.drawNext();
    this.updatePresenter();
    this.animate();
  }

  /** Resolves with the button chosen and any text typed, or null when the show ends first. */
  askForMacro({ title, text, buttons, link, default: value }) {
    return new Promise((resolve) => {
      const dialog = document.createElement("dialog");
      dialog.className = "slideshow__macro";
      const form = document.createElement("form");
      form.method = "dialog";
      const message = document.createElement("p");
      message.textContent = text;
      if (title) {
        const heading = document.createElement("h2");
        heading.textContent = title;
        form.append(heading);
        dialog.setAttribute("aria-label", title);
      }
      form.append(message);
      let field = null;
      if (value != null) {
        field = document.createElement("input");
        field.value = value;
        field.setAttribute("aria-label", text);
        form.append(field);
      }
      for (const { id, title: label } of buttons) {
        const button = document.createElement("button");
        button.textContent = label;
        button.value = String(id);
        // The browser only opens a window while the click still counts.
        if (link && id === 1) button.onclick = () => window.open(link, "_blank", "noopener");
        form.append(button);
      }
      dialog.append(form);
      const cancel = buttons.find(({ id }) => id === 2) ?? buttons.at(-1);
      dialog.onclose = () => {
        const button = Number(dialog.returnValue) || cancel.id;
        dialog.remove();
        this.macroDialog = null;
        resolve(this.active ? { button, text: field && button === 1 ? field.value : undefined } : null);
      };
      this.macroDialog = dialog;
      this.view.append(dialog);
      dialog.showModal();
    });
  }

  follow(link) {
    this.noteActivity();
    if (link.url) {
      window.open(link.url, "_blank", "noopener");
    } else if (link.zoom) {
      this.followZoom(link.zoom, link.frame);
    } else if (link.slide) {
      this.goToSlide(link.slide);
    } else if (link.customShow != null) {
      this.playCustomShow(link.customShow, link.return);
    } else {
      ({ next: () => this.next(), previous: () => this.previous(), first: () => this.go(0), last: () => this.go(this.order.length - 1), end: () => this.end() })[link.action]?.();
    }
  }

  // MARK: - The audience window

  post(message) {
    if (!this.audience || this.audience.closed) return;
    try {
      this.audience.postMessage(message, location.origin);
    } catch {
      // Closed under us.
    }
  }

  async sendFonts() {
    if (!this.engine.info?.hasEmbeddedFonts) return;
    const { result, payload } = await this.engine.call("fonts");
    this.post({ type: "fonts", fonts: result, data: payload.buffer.slice(payload.byteOffset, payload.byteOffset + payload.byteLength) });
  }

  async resend() {
    if (!this.scene) return;
    const media = {};
    for (const path of sceneMedia(this.scene)) media[path] = await this.media.blob(path);
    const elapsed = (performance.now() - this.buildStartedAt) / 1000;
    const frame = await this.frame(Number.isFinite(elapsed) ? elapsed : 1e6);
    this.post({ type: "show", scene: this.scene, frame, media, label: this.slideLabel(this.sceneID), number: this.position + 1, count: this.order.length });
    if (this.blanked) this.post({ type: "blank", on: true });
  }

  /** Asks the audience window to fill its display, handing it this click's right to go full screen where the browser can. */
  fillAudienceScreen() {
    if (!this.audience) return;
    try {
      this.audience.postMessage({ type: "fullscreen" }, { targetOrigin: location.origin, delegate: "fullscreen" });
    } catch {
      this.post({ type: "fullscreen" });
    }
    this.audience.focus();
  }

  /** Moves the audience window to the other display, asking to see the displays if need be. */
  async moveAudience() {
    const screen = await otherScreen({ ask: true });
    if (!screen || !this.audience) return;
    try {
      this.audience.moveTo(screen.availLeft, screen.availTop);
      this.audience.resizeTo(screen.availWidth, screen.availHeight);
    } catch {
      // Some browsers don't let a page move its windows.
    }
    this.placed = true;
    this.updatePresenter();
  }

  // MARK: - This window

  /** One display: the slide fills this window's screen. */
  buildSingle() {
    const view = document.createElement("div");
    view.className = "slideshow";
    view.innerHTML = `<div class="slideshow__stage"></div><div class="slideshow__blank" aria-hidden="true"></div>`;
    this.root.append(view);
    this.view = view;
    this.stage = view.querySelector(".slideshow__stage");
    if (this.timings) {
      const clock = document.createElement("output");
      clock.style.cssText = "position:absolute;top:1rem;left:1rem;padding:6px 10px;color:white;background:#000b;border-radius:10px;z-index:10;pointer-events:none";
      view.append(clock);
      const update = () => {
        const seconds = Math.floor((Date.now() - this.startedAt) / 1000);
        clock.textContent = Math.floor(seconds / 60) + ":" + String(seconds % 60).padStart(2, "0");
      };
      update();
      this.clockTimer = setInterval(update, 1000);
    }
    this.transitions = new TransitionPlayer(this.stage, (slide) => this.fit(this.stage, slide));
    showLinkTips(view);
    view.requestFullscreen?.().catch(() => {});
    view.addEventListener("click", (event) => {
      const link = event.target.closest?.("[data-link]");
      const media = event.target.closest?.("[data-media]")?.closest(".shape")?.dataset.id;
      this.clicked({ shape: event.target.closest?.(".shape")?.dataset.id, link: link ? JSON.parse(link.dataset.link) : null, media });
    });
    view.addEventListener("contextmenu", (event) => {
      event.preventDefault();
      this.previous();
    });
    document.addEventListener("fullscreenchange", this.onFullscreenChange = () => {
      // Leaving full screen with Escape ends the show, as Keynote does.
      if (!document.fullscreenElement && this.mode === "single" && this.active) this.end();
    }, { once: false });
    new ResizeObserver(() => this.fit(this.stage, this.current)).observe(this.stage);
  }

  /** Two displays: the presenter view, with the current and next slides, the notes and the time. */
  buildPresenter() {
    const t = this.t;
    const view = document.createElement("div");
    view.className = "presenter ds-window ds-dark";
    view.innerHTML = `
      <div class="presenter__bar">
        <span class="presenter__clock ds-numeric"></span>
        <span class="presenter__elapsed ds-numeric"></span>
        <span class="presenter__position ds-numeric"></span>
        <span class="presenter__spacer"></span>
        <span class="presenter__audience ds-caption"></span>
        <button class="ds-button ds-button--bordered ds-button--xs" type="button" data-action="move"></button>
        <button class="ds-button ds-button--bordered ds-button--xs" type="button" data-action="fill"></button>
        <button class="ds-button ds-button--bordered ds-button--xs" type="button" data-action="camera"></button>
        <button class="ds-button ds-button--bordered ds-button--xs" type="button" data-action="blank"></button>
        <button class="ds-button ds-button--primary ds-button--xs" type="button" data-action="end"></button>
      </div>
      <div class="presenter__main">
        <section class="presenter__current"><div class="presenter__stage"></div><div class="presenter__media-buttons"></div></section>
        <aside class="presenter__side">
          <h2 class="ds-heading-compact presenter__label"></h2>
          <div class="presenter__next"><div class="presenter__stage presenter__stage--next"></div></div>
          <h2 class="ds-heading-compact presenter__label presenter__label--notes"></h2>
          <div class="presenter__notes ds-document-content"></div>
        </aside>
      </div>
      <div class="presenter__controls">
        <button class="ds-button ds-button--bordered" type="button" data-action="previous"></button>
        <button class="ds-button ds-button--primary" type="button" data-action="next"></button>
      </div>`;
    const labels = {
      camera: t("Play.Camera"), move: t("Web.Presenter.MoveToDisplay"), fill: t("Web.Presenter.FillScreen"), blank: t("Slideshow.Blank"),
      end: t("Presenter.End"), previous: t("Slideshow.Previous"), next: t("Slideshow.Next"),
    };
    for (const button of view.querySelectorAll("[data-action]")) {
      button.textContent = labels[button.dataset.action];
      button.addEventListener("click", () => {
        switch (button.dataset.action) {
          case "move": return this.moveAudience();
          case "fill": return this.fillAudienceScreen();
          case "camera": return this.setCamera(!this.camera);
          case "blank": return this.setBlank(!this.blanked);
          case "end": return this.end();
          case "previous": return this.isManual && this.previous();
          case "next": return this.isManual && this.next();
          default: return null;
        }
      });
    }
    for (const [tool, label] of [["laser", "Play.Pointer"], ["pen", "ActionBar.Draw"], ["clear", "Play.Clear"]]) {
      const button = document.createElement("button");
      button.className = "ds-button ds-button--bordered ds-button--xs";
      button.dataset.tool = tool;
      button.textContent = t(label);
      button.onclick = () => this.toggleTool(tool);
      view.querySelector(".presenter__controls").append(button);
    }
    view.querySelector(".presenter__label").textContent = t("Presenter.Next");
    view.querySelector(".presenter__label--notes").textContent = t("Presenter.Notes");
    this.root.append(view);
    this.view = view;
    this.stage = view.querySelector(".presenter__stage");
    this.transitions = new TransitionPlayer(this.stage, (slide) => {
      this.fit(this.stage, slide);
      this.drawMediaButtons();
    });
    this.nextStage = view.querySelector(".presenter__stage--next");
    this.mediaButtons = view.querySelector(".presenter__media-buttons");
    this.stage.addEventListener("click", (event) => {
      const link = event.target.closest?.("[data-link]");
      this.clicked({ shape: event.target.closest?.(".shape")?.dataset.id, link: link ? JSON.parse(link.dataset.link) : null });
    });
    showLinkTips(this.stage);
    const resize = new ResizeObserver(() => {
      this.fit(this.stage, this.current);
      this.fit(this.nextStage, this.upcoming);
      this.drawMediaButtons();
    });
    resize.observe(this.stage);
    resize.observe(this.nextStage);
    this.clockTimer = setInterval(() => this.updateClock(), 1000);
    this.updateClock();
  }

  toggleTool(tool) {
    if (tool === "clear") {
      this.marks?.draw({ type: "clear" });
      this.post({ type: "mark", mark: { type: "clear" } });
      return;
    }
    this.tool = this.tool === tool ? null : tool;
    this.marks?.setTool(this.tool);
    for (const button of this.view?.querySelectorAll("[data-tool]") ?? []) {
      button.setAttribute("aria-pressed", String(button.dataset.tool === this.tool));
    }
  }

  drawLocal(scene, frame, transition = null) {
    if (!this.stage) return;
    this.transitions?.finish();
    const previous = this.current;
    const slide = this.drawer.draw(scene, { interactive: true });
    this.stage.replaceChildren(slide);
    this.current = slide;
    this.marks = markLayer(slide, (mark) => this.post({ type: "mark", mark }));
    this.marks.setTool(this.tool);
    this.fit(this.stage, slide);
    this.drawer.fit(slide);
    applyFrame(slide, frame);
    if (transition && previous) this.transitions?.play(transition, previous, slide);
    this.drawMediaButtons();
  }

  async drawNext() {
    if (this.mode !== "presenter") return;
    const id = this.order[this.position + 1];
    if (!id) {
      const end = document.createElement("p");
      end.className = "presenter__end ds-caption";
      end.textContent = this.t("Web.Presenter.EndOfShow");
      this.nextStage.replaceChildren(end);
      this.upcoming = null;
      return;
    }
    const scene = await this.engine.call("scene", { slide: id, playing: true });
    // The next slide as it first appears: animations that wait for a tap haven't happened yet.
    const timeline = await this.timeline(id);
    const frame = await this.engine.call("frame", { slide: id, playing: true, begun: timeline.initial, elapsed: 1e6 });
    const slide = this.drawer.draw(scene);
    this.nextStage.replaceChildren(slide);
    this.upcoming = slide;
    this.fit(this.nextStage, slide);
    this.drawer.fit(slide);
    applyFrame(slide, frame);
  }

  /** Scales a slide to fill `stage`, centred. */
  fit(stage, slide) {
    if (!stage || !slide?.slideScene) return;
    const scene = slide.slideScene;
    const scale = Math.min(stage.clientWidth / scene.w, stage.clientHeight / scene.h) || 0;
    slide.style.transform = `translate(${(stage.clientWidth - scene.w * scale) / 2}px, ${(stage.clientHeight - scene.h * scale) / 2}px) scale(${scale})`;
  }

  async updatePresenter() {
    if (this.mode !== "presenter" || !this.view) return;
    const t = this.t;
    const timeline = await this.timeline();
    const notes = this.view.querySelector(".presenter__notes");
    notes.textContent = timeline.notes || t("Presenter.NoNotes");
    notes.classList.toggle("is-empty", !timeline.notes);
    const steps = timeline.steps > timeline.initial ? ` · ${this.builds - timeline.initial}/${timeline.steps - timeline.initial}` : "";
    this.view.querySelector(".presenter__position").textContent = `${t("Slideshow.Position", this.position + 1, this.order.length)}${steps}`;
    this.view.querySelector('[data-action="blank"]').textContent = this.blanked ? t("Slideshow.Unblank") : t("Slideshow.Blank");
    this.view.querySelector('[data-action="previous"]').disabled = this.position === 0 && this.builds <= timeline.initial;
    this.view.querySelector('[data-action="fill"]').hidden = Boolean(this.audienceFullscreen);
    this.view.querySelector('[data-action="move"]').hidden = this.placed || !("getScreenDetails" in window);
    this.view.querySelector(".presenter__audience").textContent = this.blanked ? t("Presenter.Blanked") : t("Presenter.Connected");
    this.view.classList.toggle("is-blanked", this.blanked);
  }

  updateClock() {
    if (!this.view) return;
    const clock = this.view.querySelector(".presenter__clock");
    const elapsed = this.view.querySelector(".presenter__elapsed");
    if (!clock) return;
    clock.textContent = new Intl.DateTimeFormat(this.language, { timeStyle: "short" }).format(new Date());
    const seconds = Math.floor((Date.now() - this.startedAt) / 1000);
    const pad = (value) => String(value).padStart(2, "0");
    const text = `${Math.floor(seconds / 3600)}:${pad(Math.floor(seconds / 60) % 60)}:${pad(seconds % 60)}`;
    elapsed.textContent = `${this.t("Presenter.Elapsed")} ${text}`;
  }
}

/** Every picture, movie and sound a scene draws, by part. */
export function sceneMedia(scene) {
  const paths = new Set();
  if (scene.bg?.t === "image") paths.add(scene.bg.src);
  collectMedia([...scene.art, ...scene.shapes], paths);
  return paths;
}

function collectMedia(nodes, paths) {
  for (const node of nodes) {
    if (node.src) paths.add(node.src);
    if (node.media?.path) paths.add(node.media.path);
    if (node.fill?.t === "image") paths.add(node.fill.src);
    if (node.line?.paint?.t === "image") paths.add(node.line.paint.src);
    for (const paragraph of node.text?.paras ?? []) if (paragraph.bullet?.img) paths.add(paragraph.bullet.img);
    if (node.table) collectMedia(node.table.cells, paths);
    if (node.zoomScene) for (const path of sceneMedia(node.zoomScene)) paths.add(path);
    if (node.children) collectMedia(node.children, paths);
  }
}

/** The pictures whose movie or sound is playing in `root`, by shape. */
export function playingMedia(root) {
  return [...(root?.querySelectorAll(".slideshow__media") ?? [])].filter((player) => !player.paused && !player.ended).map((player) => player.dataset.shape);
}

/** Each picture's player, wherever it is shown. */
const players = new WeakMap();

/**
 * Plays or pauses the movie or sound a picture stands for, over the picture,
 * or over the whole show for a video set to play full screen. It plays the
 * trimmed part of the file, at its volume, fading in and out, and when it
 * ends it loops, rewinds or stays on its last frame as it is set to.
 */
export async function toggleMedia(slide, id, media, action = "toggle", position = 0) {
  const shape = slide?.querySelector(`.shape[data-id="${id}"]`);
  const info = shape?.querySelector("[data-media]")?.dataset.media;
  if (!shape || !info) return;
  if (shape.dataset.mediaLoading) {
    if (action === "pause" || action === "stop" || action === "togglePause") shape.dataset.mediaLoading = "cancel";
    if (action === "play") shape.dataset.mediaLoading = "1";
    return;
  }
  const settings = JSON.parse(info);
  const { kind, path } = settings;
  const [trimStart = 0, trimEnd = 0] = settings.trim ?? [];
  const [fadeIn = 0, fadeOut = 0] = settings.fade ?? [];
  const volume = settings.volume ?? 1;
  let player = players.get(shape);
  if (action === "stop" || action === "pause") {
    if (!player?.isConnected) return;
    player.pause();
    if (action === "stop") {
      player.currentTime = trimStart;
      player.remove();
      players.delete(shape);
    }
    return;
  }
  const start = Math.max(trimStart, position);
  if (player?.isConnected) {
    if (position > 0) player.currentTime = start;
    if (player.paused) {
      if (player.ended || player.currentTime >= endOf(player) - 0.05) player.currentTime = trimStart;
      player.play().catch(() => {});
    } else if (action === "toggle" || action === "togglePause") player.pause();
    return;
  }
  if (!path) return;
  shape.dataset.mediaLoading = "1";
  const url = await media.url(path);
  const cancelled = shape.dataset.mediaLoading === "cancel";
  delete shape.dataset.mediaLoading;
  if (cancelled || !url || !shape.isConnected) return;
  player = document.createElement(kind === "audio" ? "audio" : "video");
  player.className = "slideshow__media";
  player.dataset.shape = id;
  player.src = url;
  player.playsInline = true;
  player.volume = Math.min(Math.max(volume, 0), 1);
  player.muted = volume <= 0;
  players.set(shape, player);

  function endOf(element) {
    const duration = Number.isFinite(element.duration) ? element.duration : Infinity;
    return Math.max(duration - trimEnd, trimStart);
  }
  function level() {
    const time = player.currentTime;
    let value = 1;
    if (fadeIn > 0) value = Math.min(value, (time - trimStart) / fadeIn);
    if (fadeOut > 0) value = Math.min(value, (endOf(player) - time) / fadeOut);
    return Math.min(Math.max(value, 0), 1);
  }
  function finished() {
    if (settings.loop) {
      player.currentTime = trimStart;
      player.play().catch(() => {});
      return;
    }
    player.pause();
    if (settings.rewind) player.currentTime = trimStart;
    // Back to its picture, or out of sight if it shows only while playing.
    if (settings.rewind || settings.hide || settings.full) player.remove();
  }
  function tick() {
    if (!player.isConnected) return;
    if (fadeIn > 0 || fadeOut > 0) {
      const amount = level();
      player.volume = Math.min(Math.max(volume, 0), 1) * amount;
      if (kind === "video") player.style.opacity = String(amount);
    }
    if (!player.paused && trimEnd > 0 && player.currentTime >= endOf(player)) finished();
    if (!player.paused) requestAnimationFrame(tick);
  }
  player.addEventListener("loadedmetadata", () => { if (start > 0) player.currentTime = start; }, { once: true });
  player.addEventListener("play", () => requestAnimationFrame(tick));
  player.addEventListener("ended", finished);

  const stage = settings.full ? slide.closest(".slideshow__stage, .presenter__stage, .audience__stage") : null;
  if (stage) {
    player.classList.add("slideshow__media--full");
    stage.append(player);
  } else {
    shape.querySelector(".shape__body").append(player);
  }
  if (fadeIn > 0) {
    player.volume = 0;
    if (kind === "video") player.style.opacity = "0";
  }
  player.play().catch(() => {});
}

export function markLayer(slide, send) {
  const canvas = document.createElement("canvas");
  canvas.width = 1920;
  canvas.height = Math.max(1, Math.round(1920 * slide.offsetHeight / Math.max(slide.offsetWidth, 1)));
  canvas.style.cssText = "position:absolute;inset:0;width:100%;height:100%;z-index:1000;touch-action:none;pointer-events:none";
  slide.append(canvas);
  const ctx = canvas.getContext("2d");
  const ink = document.createElement("canvas");
  ink.width = canvas.width;
  ink.height = canvas.height;
  const pen = ink.getContext("2d");
  pen.strokeStyle = ctx.fillStyle = "#ff3030";
  pen.lineWidth = 8;
  pen.lineCap = "round";
  let tool;
  let last;
  function draw({ type, x, y, start }) {
    const point = [x * canvas.width, y * canvas.height];
    if (type === "clear") pen.clearRect(0, 0, ink.width, ink.height);
    if (type === "pen") {
      pen.beginPath();
      pen.moveTo(...(start || !last ? point : last));
      pen.lineTo(...point);
      pen.stroke();
      last = point;
    }
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    ctx.drawImage(ink, 0, 0);
    if (type === "laser") {
      ctx.beginPath();
      ctx.arc(...point, 16, 0, 2 * Math.PI);
      ctx.fill();
    }
  }
  function mark(event) {
    if (!tool || !canvas.hasPointerCapture(event.pointerId)) return;
    const box = canvas.getBoundingClientRect();
    const message = { type: tool, start: event.type === "pointerdown", x: (event.clientX - box.left) / box.width, y: (event.clientY - box.top) / box.height };
    draw(message);
    send(message);
  }
  canvas.onpointerdown = (event) => { canvas.setPointerCapture(event.pointerId); mark(event); };
  canvas.onpointermove = mark;
  canvas.onlostpointercapture = () => { draw({ type: "end" }); send?.({ type: "end" }); };
  return { draw, setTool(value) {
    tool = value;
    canvas.style.pointerEvents = tool ? "auto" : "none";
    canvas.style.cursor = tool ? "crosshair" : "";
  } };
}
