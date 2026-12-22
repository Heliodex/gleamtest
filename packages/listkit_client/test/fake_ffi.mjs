// Just enough of the DOM for measuring slots and running the frame loop under Node.
const slot = ({ id, y, height, hidden }) => ({
	dataset: id === "" ? {} : { id },
	getAttribute: name => (name === "aria-hidden" ? (hidden ? "true" : "false") : null),
	getBoundingClientRect: () => ({ y, height }),
})

export function page(rows) {
	const slots = rows.toArray().map(([id, y, height, hidden]) => slot({ id, y, height, hidden }))
	globalThis.document = { querySelectorAll: () => slots }
	globalThis.window = { requestAnimationFrame: callback => callback(16) }
}
