// Decodeurs JSON minimalistes : chaque fonction recoit le chemin courant
// pour produire un message d'erreur lisible ("response.sections[2].mode : ...").

exception DecodeError(string)

let fail = (path, expected) => throw(DecodeError(`${path} : ${expected} attendu`))

let object = (json: JSON.t, path) =>
  switch json {
  | Object(dict) => dict
  | _ => fail(path, "objet")
  }

let string = (json: JSON.t, path) =>
  switch json {
  | String(value) => value
  | _ => fail(path, "texte")
  }

let float = (json: JSON.t, path) =>
  switch json {
  | Number(value) => value
  | _ => fail(path, "nombre")
  }

let int = (json, path) => float(json, path)->Float.toInt

let array = (json: JSON.t, path, decodeItem) =>
  switch json {
  | Array(items) =>
    items->Array.mapWithIndex((item, index) => decodeItem(item, `${path}[${Int.toString(index)}]`))
  | _ => fail(path, "tableau")
  }

let field = (dict, key, path, decodeValue) => {
  let fieldPath = `${path}.${key}`
  switch dict->Dict.get(key) {
  | Some(value) => decodeValue(value, fieldPath)
  | None => fail(fieldPath, "champ")
  }
}

let optionalField = (dict, key, path, decodeValue) =>
  switch dict->Dict.get(key) {
  | None | Some(JSON.Null) => None
  | Some(value) => Some(decodeValue(value, `${path}.${key}`))
  }
