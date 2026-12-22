export const new_log = () => ({ items: [] })
export const log = (l, v) => { l.items.push(v) }
import { toList } from "./gleam.mjs"
export const read = l => toList(l.items)
