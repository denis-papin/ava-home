// Decodeurs JSON minimalistes : chaque fonction recoit le chemin courant
// pour produire un message d'erreur lisible ("response.sections[2].mode : ...").

exception DecodeError(string)

// Un decodeur transforme une valeur JSON (situee a `path`) en valeur typee.
type decoder<'a> = (JSON.t, string) => 'a

let fail = (path: string, expected: string): 'a =>
  throw(DecodeError(`${path} : ${expected} attendu`))

let object = (json: JSON.t, path: string): dict<JSON.t> =>
  switch json {
  | Object(dict) => dict
  | _ => fail(path, "objet")
  }

let string = (json: JSON.t, path: string): string =>
  switch json {
  | String(value) => value
  | _ => fail(path, "texte")
  }

let float = (json: JSON.t, path: string): float =>
  switch json {
  | Number(value) => value
  | _ => fail(path, "nombre")
  }

let int = (json: JSON.t, path: string): int => float(json, path)->Float.toInt

let array = (json: JSON.t, path: string, decodeItem: decoder<'a>): array<'a> =>
  switch json {
  | Array(items) =>
    items->Array.mapWithIndex((item: JSON.t, index: int): 'a =>
      decodeItem(item, `${path}[${Int.toString(index)}]`)
    )
  | _ => fail(path, "tableau")
  }

let field = (dict: dict<JSON.t>, key: string, path: string, decodeValue: decoder<'a>): 'a => {
  let fieldPath: string = `${path}.${key}`
  switch dict->Dict.get(key) {
  | Some(value) => decodeValue(value, fieldPath)
  | None => fail(fieldPath, "champ")
  }
}

let optionalField = (
  dict: dict<JSON.t>,
  key: string,
  path: string,
  decodeValue: decoder<'a>,
): option<'a> =>
  switch dict->Dict.get(key) {
  | None | Some(JSON.Null) => None
  | Some(value) => Some(decodeValue(value, `${path}.${key}`))
  }
