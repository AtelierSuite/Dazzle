// The audience's window in a slideshow with a presenter view (slideshow.js):
// it draws what the presenter's window sends, filling its display, and sends
// back the keys and clicks it receives. It has no engine of its own.

import "../design/base.js";
import { loadStrings, t } from "./i18n.js";
import { SlideDrawer, MediaStore, applyFrame } from "./slide.js";
import { markLayer, toggleMedia, showLinkTips, playingMedia } from "./slideshow.js";
import { TransitionPlayer } from "./transition.js";

const stage = document.querySelector(".audience__stage");
const fill = document.querySelector(".audience__fill");
const announcer = document.querySelector(".audience__announcer");
/** Pictures and movies the presenter's window hands over with each slide. */
const media = new MediaStore(null);
const drawer = new SlideDrawer(media);
let current = null;
let marks;
const transitions = new TransitionPlayer(stage, (slide) => {
  current = slide;
  fit();
});

const owner = window.opener;
const tell = (message) => {
  try {
    owner?.postMessage(message, location.origin);
  } catch {
    // The presenter's window has gone.
  }
};

function fit() {
  if (!current?.slideScene) return;
  const scene = current.slideScene;
  const scale = Math.min(stage.clientWidth / scene.w, stage.clientHeight / scene.h) || 0;
  current.style.transform = `translate(${(stage.clientWidth - scene.w * scale) / 2}px, ${(stage.clientHeight - scene.h * scale) / 2}px) scale(${scale})`;
}

async function goFullScreen() {
  if (document.fullscreenElement) return;
  try {
    await document.documentElement.requestFullscreen({ navigationUI: "hide" });
  } catch {
    // Wants a click here first: the button says so.
    fill.hidden = false;
  }
}

function fullscreenChanged() {
  const on = Boolean(document.fullscreenElement);
  fill.hidden = on;
  document.body.classList.toggle("is-fullscreen", on);
  tell({ type: "fullscreen", on });
}

window.addEventListener("message", async (event) => {
  if (event.origin !== location.origin || event.source !== owner) return;
  const message = event.data ?? {};
  switch (message.type) {
    case "mark": marks?.draw(message.mark); break;
    case "show": {
      for (const [path, blob] of Object.entries(message.media ?? {})) media.adopt(path, blob);
      transitions.finish();
      const previous = current;
      const slide = drawer.draw(message.scene, { interactive: true });
      stage.replaceChildren(slide);
      current = slide;
      marks = markLayer(slide);
      fit();
      drawer.fit(slide);
      applyFrame(slide, message.frame);
      // The slide arrives with the transition the presenter's window worked out.
      if (message.transition && previous) transitions.play(message.transition, previous, slide);
      document.title = t("Slideshow.Position", message.number, message.count);
      // The slide's title names it to assistive technology, as on the Mac.
      if (message.label) {
        stage.setAttribute("role", "group");
        stage.setAttribute("aria-label", message.label);
        announcer.textContent = message.label;
      }
      break;
    }
    case "frame":
      if (current) applyFrame(current, message.frame);
      break;
    case "transitionEnd":
      transitions.finish();
      break;
    case "blank":
      document.body.classList.toggle("is-blanked", Boolean(message.on));
      break;
    case "media":
      if (message.action === "stop" && !message.id) {
        for (const player of stage.querySelectorAll(".slideshow__media")) player.remove();
        reported = "";
      } else {
        toggleMedia(current, message.id, media, message.action, message.position);
      }
      break;
    case "fonts": {
      const bytes = new Uint8Array(message.data);
      for (const font of message.fonts) {
        const face = new FontFace(font.family, bytes.slice(font.offset, font.offset + font.length), {
          weight: font.bold ? "700" : "400", style: font.italic ? "italic" : "normal",
        });
        try {
          document.fonts.add(await face.load());
        } catch {
          // A font the browser can't read is drawn in another.
        }
      }
      if (current) drawer.fit(current);
      break;
    }
    case "fullscreen":
      // Sent with the presenter's click, which this window may use to go full screen.
      goFullScreen();
      break;
    case "end":
      window.close();
      break;
    default:
      break;
  }
});

// What is playing, so the presenter's window can offer to play the rest.
let reported = "";
function reportMedia() {
  const playing = playingMedia(stage);
  const key = playing.join(",");
  if (key === reported) return;
  reported = key;
  tell({ type: "mediaState", playing });
}
for (const name of ["play", "pause", "ended", "emptied"]) stage.addEventListener(name, () => queueMicrotask(reportMedia), true);

window.addEventListener("keydown", (event) => {
  // Keys a clicker or keyboard sends here run the show from the presenter's window.
  if (event.key === "f" || event.key === "F") {
    goFullScreen();
    return;
  }
  // Q on its own ends the show; with a modifier it is the browser's.
  if ((event.key === "q" || event.key === "Q") && (event.metaKey || event.ctrlKey || event.altKey)) return;
  event.preventDefault();
  tell({ type: "key", key: event.key, shift: event.shiftKey });
});

stage.addEventListener("click", (event) => {
  if (!document.fullscreenElement && !fill.hidden) goFullScreen();
  const link = event.target.closest?.("[data-link]");
  const movie = event.target.closest?.("[data-media]")?.closest(".shape")?.dataset.id;
  tell({ type: "click", shape: event.target.closest?.(".shape")?.dataset.id, link: link ? JSON.parse(link.dataset.link) : null, media: movie ?? null });
});
showLinkTips(stage);
stage.addEventListener("contextmenu", (event) => {
  event.preventDefault();
  tell({ type: "key", key: "ArrowLeft" });
});

fill.addEventListener("click", (event) => {
  event.stopPropagation();
  goFullScreen();
});
document.addEventListener("fullscreenchange", fullscreenChanged);
new ResizeObserver(fit).observe(stage);
window.addEventListener("pagehide", () => tell({ type: "closed" }));

loadStrings().then(() => {
  fill.textContent = t("Web.Presenter.FillScreen");
  if (!owner) {
    // Opened on its own: there is no show to follow.
    window.close();
    return;
  }
  // Already full screen when the browser opened it so (the `fullscreen` window feature).
  fill.hidden = Boolean(document.fullscreenElement);
  tell({ type: "ready" });
});
