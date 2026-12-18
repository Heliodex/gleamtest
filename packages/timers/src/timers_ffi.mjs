export function setInterval(milliseconds, callback) {
  const id = setInterval(callback, milliseconds);
  return () => clearInterval(id);
}

export function setTimeout(milliseconds, callback) {
  const id = setTimeout(callback, milliseconds);
  return () => clearTimeout(id);
}
