// The exported names shadow the globals in this module, so both timers are reached through globalThis.
export function setInterval(milliseconds, callback) {
  const id = globalThis.setInterval(callback, milliseconds);
  return () => globalThis.clearInterval(id);
}

export function setTimeout(milliseconds, callback) {
  const id = globalThis.setTimeout(callback, milliseconds);
  return () => globalThis.clearTimeout(id);
}
