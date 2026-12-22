// A fake page with 1 target element and recorded requests, so the listeners can be driven under Node.
class FakeElement {
	constructor(attributes = {}, dataset = {}, fields = []) {
		Object.assign(this, { attributes, dataset, fields, wasReset: false, innerHTML: "" })
	}
	getAttribute(name) { return this.attributes[name] ?? null }
	closest() { return this.attributes.search ? this : null }
	reset() { this.wasReset = true }
}

let listeners, target, requests

export function page(status, formError, body) {
	listeners = {}
	requests = []
	target = new FakeElement()
	globalThis.Element = FakeElement
	globalThis.document = {
		addEventListener: (type, listener) => { listeners[type] = listener },
		querySelector: selector => (selector === "#list" ? target : null),
	}
	globalThis.window = { location: { href: "http://app.test/page" }, confirm: () => false }
	Object.defineProperty(globalThis, "location", { value: globalThis.window.location, configurable: true })
	globalThis.FormData = class { constructor(form) { return form.fields } }
	globalThis.fetch = async request => {
		requests.push(`${request.method} ${request.url} hx=${request.headers.get("hx-request")} ${await request.text()}`)
		return new Response(body, { status, headers: formError ? { "x-form-error": "true" } : {} })
	}
}

export function form(method, targetSelector, className, confirm) {
	return new FakeElement(
		{ method, action: "/items", class: className },
		{ target: targetSelector, ...(confirm ? { confirm } : {}) },
		[["name", "a b"]],
	)
}

export function search_field() {
	const found = form("get", "#list", "", "")
	found.attributes.search = "yes"
	found.attributes.name = "q"
	return found
}

export function fire(type, element) {
	const event = { target: element, prevented: false, preventDefault() { this.prevented = true } }
	listeners[type](event)
	return event.prevented
}

export const shown = () => target.innerHTML
export const was_reset = element => element.wasReset
export const sent = () => requests.join("\n")
