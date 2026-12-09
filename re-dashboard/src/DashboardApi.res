type status =
  | @as("STOP") Stop
  | @as("CFT") Comfort
  | @as("ECO") Eco

type room = {
  id: string,
  label: string,
  temperature: string,
  targetTemperature: string,
  elapsedLabel: string,
  tsCreate: option<string>,
  status: status,
}

type roomDefinition = {
  id: string,
  label: string,
  targetKey: string,
}

let roomDefinitions: array<roomDefinition> = [
  {id: "salon", label: "Salon", targetKey: "tc_salon"},
  {id: "bureau", label: "Bureau", targetKey: "tc_bureau"},
  {id: "chambre", label: "Chambre", targetKey: "tc_chambre"},
  {id: "couloir", label: "Couloir", targetKey: "tc_couloir"},
]

let defaultApiOrigin: string = "http://127.0.0.1:2090"

// Remplace statiquement par Vite au build ; absent hors Vite (tests Node).
let configuredOrigin: Nullable.t<string> = %raw(`import.meta.env?.VITE_DASHBOARD_API_ORIGIN`)

let getApiBaseUrl = (): string => {
  let origin: string = switch configuredOrigin->Nullable.toOption {
  | Some(origin) if origin != "" => origin
  | _ => defaultApiOrigin
  }
  let origin: string =
    origin->String.endsWith("/") ? origin->String.slice(~start=0, ~end=-1) : origin
  `${origin}/dashboard-api`
}

// Toute valeur inconnue est consideree comme un arret.
let parseStatus = (value: string): status =>
  switch value->String.toUpperCase {
  | "CFT" => Comfort
  | "ECO" => Eco
  | _ => Stop
  }

let statusToString = (status: status): string => (status :> string)

let nextStatus = (status: status): status =>
  switch status {
  | Stop => Comfort
  | Comfort => Eco
  | Eco => Stop
  }

let statusLabel = (status: status): string =>
  switch status {
  | Comfort => "En chauffe"
  | Eco => "Desactive"
  | Stop => "Arret"
  }

let statusTone = (status: status): string =>
  switch status {
  | Comfort => "green"
  | Eco => "yellow"
  | Stop => "red"
  }

let formatElapsed = (tsCreate: string): string => {
  let createdAtMs: float = Date.fromString(tsCreate)->Date.getTime
  if Float.isNaN(createdAtMs) {
    "--"
  } else {
    let diffMs: float = Math.max(0., Date.now() -. createdAtMs)
    let totalMinutes: int = Math.floor(diffMs /. 60000.)->Float.toInt
    let hours: int = totalMinutes / 60
    let minutes: int = mod(totalMinutes, 60)
    hours > 0
      ? `${Int.toString(hours)} h ${Int.toString(minutes)} min`
      : `${Int.toString(minutes)} min`
  }
}

let createPlaceholderRooms = (): array<room> =>
  roomDefinitions->Array.map(({id, label}: roomDefinition): room => {
    id,
    label,
    temperature: "--",
    targetTemperature: "--",
    elapsedLabel: "--",
    tsCreate: None,
    status: Stop,
  })

// /index/data renvoie un objet plat de chaines : "<piece>_temperature", "<piece>_status"...
let decodeRooms = (json: JSON.t): array<room> => {
  let payload: dict<JSON.t> = json->Decode.object("index/data")
  let text = (key: string): option<string> =>
    Decode.optionalField(payload, key, "index/data", Decode.string)

  roomDefinitions->Array.map(({id, label, targetKey}: roomDefinition): room => {
    let tsCreate: option<string> = text(`${id}_ts_create`)
    {
      id,
      label,
      temperature: text(`${id}_temperature`)->Option.getOr("--"),
      targetTemperature: text(targetKey)->Option.getOr("--"),
      elapsedLabel: switch text(`${id}_elapse`) {
      | Some(elapsed) => elapsed
      | None => tsCreate->Option.mapOr("--", formatElapsed)
      },
      tsCreate,
      status: text(`${id}_status`)->Option.mapOr(Stop, parseStatus),
    }
  })
}

let fetchDashboardRooms = async (apiBaseUrl: string): array<room> => {
  let response: Http.response = await Http.fetch(`${apiBaseUrl}/index/data`, {cache: "no-store"})
  if !(response->Http.ok) {
    throw(
      Http.HttpError(`dashboard-api /index/data a repondu ${Int.toString(response->Http.status)}`),
    )
  }
  decodeRooms(await response->Http.json)
}

let spinRadiatorStatus = async (
  apiBaseUrl: string,
  roomId: string,
  currentStatus: status,
): status => {
  let targetStatus: status = nextStatus(currentStatus)
  let response: Http.response = await Http.fetch(
    `${apiBaseUrl}/index/radiator/${roomId}`,
    {
      method_: "POST",
      headers: dict{"Content-Type": "application/json"},
      body: JSON.stringify(JSON.Object(dict{"mode": JSON.String(statusToString(targetStatus))})),
    },
  )
  if !(response->Http.ok) {
    throw(
      Http.HttpError(
        `dashboard-api /index/radiator/${roomId} a repondu ${Int.toString(response->Http.status)}`,
      ),
    )
  }

  // La reponse peut confirmer le mode applique ; sinon on garde le mode demande.
  switch await Http.jsonOrNone(response) {
  | Some(Object(body)) =>
    switch (body->Dict.get("status"), body->Dict.get("mode")) {
    | (Some(String(value)), _) | (_, Some(String(value))) => parseStatus(value)
    | _ => targetStatus
    }
  | _ => targetStatus
  }
}

let replaceRoomStatus = (rooms: array<room>, roomId: string, status: status): array<room> =>
  rooms->Array.map((room: room): room => room.id == roomId ? {...room, status} : room)
