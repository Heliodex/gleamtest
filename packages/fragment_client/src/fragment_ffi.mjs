// The fragment client's remaining primitives: form data and reset, which Plinth has no binding for, and a mutable cell for the search debounce, which Gleam cannot express.

export const form_params = (form) => new URLSearchParams(new FormData(form)).toString()

export function form_reset(form) {
	form.reset()
}

export const make_cell = (value) => ({ value })

export const cell_get = (cell) => cell.value

export function cell_set(cell, value) {
	cell.value = value
}
