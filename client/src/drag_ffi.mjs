import { toList } from "./gleam.mjs";
import { Slot } from "../shared/page.mjs";

// Measure every live todo slot, top to bottom. Transforms are stripped from the reading (getBoundingClientRect includes them) by subtracting the current translateY, so measurements taken mid-animation still describe the resting layout.
export function measureSlots() {
  const slots = [...document.querySelectorAll(".todo-slot[data-id]")]
    .filter((el) => el.getAttribute("aria-hidden") !== "true")
    .map((el) => {
      const rect = el.getBoundingClientRect();
      const shift = new DOMMatrixReadOnly(getComputedStyle(el).transform).m42;
      return new Slot(Number(el.dataset.id), rect.top - shift, rect.height);
    });
  return toList(slots);
}

// Window-level listeners, installed once: once a drag starts the pointer can leave the handle (and the list), so the handle's own events aren't enough.
// They only dispatch while a drag is active, so ordinary mouse movement doesn't re-render the app.
let dragging = false;

export function setDragging(value) {
  dragging = value;
  document.documentElement.classList.toggle("is-dragging", value);
}

export function listenPointer(onMove, onRelease) {
  const release = () => dragging && onRelease();
  window.addEventListener("pointermove", (event) => {
    if (dragging) onMove(event.clientY);
  });
  window.addEventListener("pointerup", release);
  window.addEventListener("pointercancel", release);
  window.addEventListener("blur", release);
}

export function focusHandle(id) {
  document
    .querySelector(`.todo-slot[data-id="${id}"] .todo__handle`)
    ?.focus({ preventScroll: true });
}
