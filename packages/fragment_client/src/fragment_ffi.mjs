import { Result$Ok, Result$Error } from "../prelude.mjs";

// DOM and fetch primitives for fragment_client.gleam. Everything the Gleam
// side cannot express itself lives here; all decisions live in Gleam.

export function add_listener(kind, callback) {
  document.addEventListener(kind, (event) => callback(event));
}

export function prevent_default(event) {
  event.preventDefault();
}

export function target_form(event) {
  return event.target;
}

export function target_element(event) {
  return event.target;
}

export function closest_search_form(element) {
  const form = element.closest ? element.closest("form[data-fragment-search]") : null;
  return [form !== null, form];
}

export function element_name(element) {
  return element.name || "";
}

export function dataset_get(form, key) {
  return form.dataset[key] ?? "";
}

export function form_action(form) {
  return form.action;
}

export function form_method(form) {
  return form.method;
}

export function form_has_class(form, name) {
  return form.classList.contains(name);
}

export function form_reset(form) {
  form.reset();
}

export function form_params(form) {
  return new URLSearchParams(new FormData(form)).toString();
}

export function query_exists(selector) {
  return document.querySelector(selector) !== null;
}

export function set_inner_html(selector, html) {
  const target = document.querySelector(selector);
  if (!target) return false;
  target.innerHTML = html;
  return true;
}

export function confirm_dialog(message) {
  return window.confirm(message);
}

// Fetch with the HX-Request header, then report [ok, has X-Form-Error, body].
export async function fetch_and_text(url, method, body, callback) {
  try {
    const options = { method, headers: { "HX-Request": "true" } };
    if (method !== "GET") {
      options.body = body;
      options.headers["Content-Type"] = "application/x-www-form-urlencoded";
    }
    const res = await fetch(url, options);
    const text = await res.text();
    callback(Result$Ok([res.ok, res.headers.get("x-form-error") !== null, text]));
  } catch {
    callback(Result$Error(undefined));
  }
}

// A mutable cell holding a Gleam function, for the search debounce cancel.
export function make_cell(value) {
  return { value };
}

export function cell_get(cell) {
  return cell.value;
}

export function cell_set(cell, value) {
  cell.value = value;
}
