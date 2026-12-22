// A stand-in for the page's location and the network, so invoke can run under Node.
export const requests = []

export function serve(status, body) {
	globalThis.window = { location: { origin: "http://app.test" } }
	globalThis.self = globalThis.window
	Object.defineProperty(globalThis, "location", { value: globalThis.window.location, configurable: true })
	globalThis.fetch = async request => {
		if (status === 0) throw new TypeError("offline")
		requests.push(`${request.method} ${request.url} ${await request.text()}`)
		return new Response(body, { status })
	}
}

export const last_request = () => requests[requests.length - 1]
