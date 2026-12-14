export function waitForClick(id) {
  return new Promise((resolve) => {
    const el = document.getElementById(id);
    el.addEventListener("click", () => resolve(undefined), { once: true });
  });
}

export function setText(id, text) {
  const el = document.getElementById(id);
  if (el) {
    el.textContent = text;
  }
}
