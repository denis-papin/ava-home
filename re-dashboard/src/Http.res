// Bindings fetch : la stdlib ReScript 12 n'en fournit pas.

type response

type requestInit = {
  @as("method") method_?: string,
  headers?: dict<string>,
  body?: string,
  cache?: string,
}

exception HttpError(string)

@val external fetch: (string, requestInit) => promise<response> = "fetch"
@get external ok: response => bool = "ok"
@get external status: response => int = "status"
@send external json: response => promise<JSON.t> = "json"
@val external encodeURIComponent: string => string = "encodeURIComponent"

// Corps JSON de la reponse, ou None s'il est absent ou invalide.
let jsonOrNone = async response =>
  try {
    Some(await response->json)
  } catch {
  | _ => None
  }

let queryString = params =>
  params
  ->Array.map(((key, value)) => `${encodeURIComponent(key)}=${encodeURIComponent(value)}`)
  ->Array.join("&")
