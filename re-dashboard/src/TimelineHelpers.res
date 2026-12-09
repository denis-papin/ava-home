// ---------- Reponse de /room_temperature_by_mode ----------

type reading = {
  temperature: float,
  measuredAt: string,
}

type section = {
  mode: string,
  startDateTime: string,
  endDateTime: string,
  temperatures: array<reading>,
}

type response = {
  room: string,
  startDateTime: string,
  endDateTime: string,
  sectionCount: option<int>,
  sections: array<section>,
}

let decodeReading = (json: JSON.t, path: string): reading => {
  let dict: dict<JSON.t> = json->Decode.object(path)
  {
    temperature: dict->Decode.field("temperature", path, Decode.float),
    measuredAt: dict->Decode.field("measuredAt", path, Decode.string),
  }
}

let decodeSection = (json: JSON.t, path: string): section => {
  let dict: dict<JSON.t> = json->Decode.object(path)
  {
    mode: dict->Decode.field("mode", path, Decode.string),
    startDateTime: dict->Decode.field("startDateTime", path, Decode.string),
    endDateTime: dict->Decode.field("endDateTime", path, Decode.string),
    temperatures: dict->Decode.field("temperatures", path, (json: JSON.t, path: string): array<
      reading,
    > => json->Decode.array(path, decodeReading)),
  }
}

let decodeResponse = (json: JSON.t): response => {
  let path: string = "room_temperature_by_mode"
  let dict: dict<JSON.t> = json->Decode.object(path)
  {
    room: dict->Decode.field("room", path, Decode.string),
    startDateTime: dict->Decode.field("startDateTime", path, Decode.string),
    endDateTime: dict->Decode.field("endDateTime", path, Decode.string),
    sectionCount: dict->Decode.optionalField("sectionCount", path, Decode.int),
    sections: switch dict->Decode.optionalField("sections", path, (
      json: JSON.t,
      path: string,
    ): array<section> => json->Decode.array(path, decodeSection)) {
    | Some(sections) => sections
    | None => []
    },
  }
}

// ---------- Modes radiateur ----------

type modeTone =
  | Heat
  | Eco
  | Frost
  | Stop
  | Neutral

let modeTone = (mode: string): modeTone =>
  switch mode->String.toUpperCase {
  | "CFT" | "CRF" => Heat
  | "ECO" => Eco
  | "FRO" => Frost
  | "STOP" => Stop
  | _ => Neutral
  }

let colorForTone = (tone: modeTone): string =>
  switch tone {
  | Heat => "rgba(220, 95, 69, 0.22)"
  | Eco => "rgba(98, 153, 120, 0.22)"
  | Frost => "rgba(130, 176, 228, 0.22)"
  | Stop => "rgba(92, 135, 198, 0.22)"
  | Neutral => "rgba(188, 168, 130, 0.22)"
  }

let legendClassForTone = (tone: modeTone): string =>
  switch tone {
  | Heat => "timelineLegend__swatch--heat"
  | Eco => "timelineLegend__swatch--eco"
  | Frost => "timelineLegend__swatch--frost"
  | Stop => "timelineLegend__swatch--stop"
  | Neutral => "timelineLegend__swatch--neutral"
  }

// ---------- Dates et formatage ----------

// L'API renvoie des dates UTC, parfois sans le "Z" final.
let parseApiDate = (value: string): Date.t =>
  Date.fromString(value->String.endsWith("Z") ? value : value ++ "Z")

let pad2 = (value: int): string => value < 10 ? `0${Int.toString(value)}` : Int.toString(value)

let toLocalInputValue = (date: Date.t): string =>
  `${Int.toString(date->Date.getFullYear)}-${pad2(date->Date.getMonth + 1)}-${pad2(
      date->Date.getDate,
    )}T${pad2(date->Date.getHours)}:${pad2(date->Date.getMinutes)}`

let toApiDateTime = (value: string): string => value->String.length == 16 ? value ++ ":00" : value

let hourMinute = (date: Date.t): string =>
  `${pad2(date->Date.getHours)}:${pad2(date->Date.getMinutes)}`

let monthNames: array<string> = [
  "Jan",
  "Feb",
  "Mar",
  "Apr",
  "May",
  "Jun",
  "Jul",
  "Aug",
  "Sep",
  "Oct",
  "Nov",
  "Dec",
]

let formatDateLabel = (value: string): string => {
  let date: Date.t = parseApiDate(value)
  let month: string = monthNames->Array.get(date->Date.getMonth)->Option.getOr("?")
  `${month} ${Int.toString(date->Date.getDate)}, ${hourMinute(date)}`
}

let formatTemp = (value: float): string => `${value->Float.toFixed(~digits=1)}°C`

let capitalize = (value: string): string =>
  value == ""
    ? value
    : value->String.slice(~start=0, ~end=1)->String.toUpperCase ++ value->String.slice(~start=1)

type resolvedOptions = {timeZone?: string}
type dateTimeFormat
@new @scope("Intl") external makeDateTimeFormat: unit => dateTimeFormat = "DateTimeFormat"
@send external resolvedOptions: dateTimeFormat => resolvedOptions = "resolvedOptions"

let timezoneLabel = (): string => {
  let offsetMinutes: int = -(Date.make()->Date.getTimezoneOffset)
  let sign: string = offsetMinutes >= 0 ? "+" : "-"
  let absoluteMinutes: int = Math.Int.abs(offsetMinutes)
  let zoneName: string = switch makeDateTimeFormat()->resolvedOptions {
  | {timeZone} if timeZone != "" => timeZone
  | _ => "Local time"
  }
  `${zoneName}, UTC${sign}${pad2(absoluteMinutes / 60)}:${pad2(mod(absoluteMinutes, 60))}`
}

// ---------- Filtres ----------

type filters = {
  room: string,
  startDateTime: string,
  endDateTime: string,
}

let makeDefaultTimelineFilters = (): filters => {
  let now: Date.t = Date.make()
  let startDate: Date.t = Date.fromTime(now->Date.getTime -. 24. *. 60. *. 60. *. 1000.)
  {
    room: "bureau",
    startDateTime: toLocalInputValue(startDate),
    endDateTime: toLocalInputValue(now),
  }
}

type form
type formData
@new external makeFormData: form => formData = "FormData"
@send @return(nullable) external formDataGet: (formData, string) => option<string> = "get"

let readTimelineFilters = (form: form): filters => {
  let formData: formData = makeFormData(form)
  let text = (key: string): string => formData->formDataGet(key)->Option.getOr("")
  {
    room: switch text("room") {
    | "" => "bureau"
    | room => room
    },
    startDateTime: text("startDateTime"),
    endDateTime: text("endDateTime"),
  }
}

let fetchRoomTemperatureByMode = async (
  apiBaseUrl: string,
  room: string,
  startDateTime: string,
  endDateTime: string,
): response => {
  let query: string = Http.queryString([
    ("room", room),
    ("startDateTime", toApiDateTime(startDateTime)),
    ("endDateTime", toApiDateTime(endDateTime)),
  ])
  let response: Http.response = await Http.fetch(
    `${apiBaseUrl}/room_temperature_by_mode?${query}`,
    {cache: "no-store"},
  )

  if !(response->Http.ok) {
    let apiMessage: option<string> = switch await Http.jsonOrNone(response) {
    | Some(Object(body)) =>
      switch body->Dict.get("error") {
      | Some(String(message)) => Some(message)
      | _ => None
      }
    | _ => None
    }
    throw(
      Http.HttpError(
        apiMessage->Option.getOr(`dashboard-api a repondu ${Int.toString(response->Http.status)}`),
      ),
    )
  }

  decodeResponse(await response->Http.json)
}

// ---------- View model du graphique ----------

type legendItem = {
  mode: string,
  tone: modeTone,
}

type statItem = {
  label: string,
  value: string,
}

type chartRect = {
  x: float,
  y: float,
  width: float,
  height: float,
  fill: string,
}

type chartGuide = {
  lineX1: float,
  lineY1: float,
  lineX2: float,
  lineY2: float,
  labelX: float,
  labelY: float,
  text: string,
  textAnchor: string,
}

type chartPoint = {
  cx: float,
  cy: float,
}

type chartModel = {
  viewBox: string,
  linePath: string,
  axisBottomY: float,
  axisLeftX: float,
  axisRightX: float,
  axisTopY: float,
  axisLabelX: string,
  axisLabelY: string,
  axisLabelXPosX: float,
  axisLabelXPosY: float,
  axisLabelYPosX: float,
  axisLabelYPosY: float,
  axisLabelYRotate: string,
  rects: array<chartRect>,
  yGuides: array<chartGuide>,
  xGuides: array<chartGuide>,
  points: array<chartPoint>,
}

type viewModel = {
  chart: option<chartModel>,
  emptyMessage: option<string>,
  legend: array<legendItem>,
  stats: array<statItem>,
  status: string,
  title: string,
  subtitle: string,
}

let uniqueModes = (sections: array<section>): array<string> =>
  sections->Array.reduce([], (modes: array<string>, section: section): array<string> =>
    modes->Array.includes(section.mode) ? modes : modes->Array.concat([section.mode])
  )

let legendFor = (sections: array<section>): array<legendItem> =>
  uniqueModes(sections)->Array.map((mode: string): legendItem => {mode, tone: modeTone(mode)})

let computeStats = (readings: array<reading>): array<statItem> =>
  switch readings[0] {
  | None => []
  | Some(first) =>
    let (min, max, total): (float, float, float) =
      readings->Array.reduce((first.temperature, first.temperature, 0.), (
        (min, max, total): (float, float, float),
        reading: reading,
      ): (float, float, float) => (
        Math.min(min, reading.temperature),
        Math.max(max, reading.temperature),
        total +. reading.temperature,
      ))
    let count: int = readings->Array.length
    [
      {label: "Samples", value: Int.toString(count)},
      {label: "Minimum", value: formatTemp(min)},
      {label: "Maximum", value: formatTemp(max)},
      {label: "Average", value: formatTemp(total /. Int.toFloat(count))},
    ]
  }

// Une plage nulle (ou invalide) ferait diviser par zero.
let nonZero = (value: float): float => value == 0. || Float.isNaN(value) ? 1. : value

let buildChart = (data: response, readings: array<reading>): chartModel => {
  let width: float = 1100.
  let height: float = 520.
  let marginLeft: float = 62.
  let marginRight: float = 24.
  let marginTop: float = 28.
  let marginBottom: float = 52.
  let plotWidth: float = width -. marginLeft -. marginRight
  let plotHeight: float = height -. marginTop -. marginBottom
  let startMs: float = parseApiDate(data.startDateTime)->Date.getTime
  let endMs: float = parseApiDate(data.endDateTime)->Date.getTime

  let temperatures: array<float> =
    readings->Array.map((reading: reading): float => reading.temperature)
  let minTemp: float = Math.minMany(temperatures)
  let maxTemp: float = Math.maxMany(temperatures)
  let padding: float = maxTemp -. minTemp > 0.5 ? (maxTemp -. minTemp) *. 0.14 : 0.5
  let yMin: float = minTemp -. padding
  let yMax: float = maxTemp +. padding
  let xRange: float = nonZero(endMs -. startMs)
  let yRange: float = nonZero(yMax -. yMin)
  let xFor = (ms: float): float => marginLeft +. (ms -. startMs) /. xRange *. plotWidth
  let yFor = (temp: float): float =>
    marginTop +. plotHeight -. (temp -. yMin) /. yRange *. plotHeight
  let xForDate = (value: string): float => xFor(parseApiDate(value)->Date.getTime)

  let linePath: string =
    readings
    ->Array.mapWithIndex((reading: reading, index: int): string => {
      let x: string = xForDate(reading.measuredAt)->Float.toFixed(~digits=2)
      let y: string = yFor(reading.temperature)->Float.toFixed(~digits=2)
      `${index == 0 ? "M" : "L"} ${x} ${y}`
    })
    ->Array.join(" ")

  let rects: array<chartRect> = data.sections->Array.map((section: section): chartRect => {
    let startX: float = xForDate(section.startDateTime)
    let endX: float = xForDate(section.endDateTime)
    {
      x: startX,
      y: marginTop,
      width: Math.max(0., endX -. startX),
      height: plotHeight,
      fill: colorForTone(modeTone(section.mode)),
    }
  })

  let yGuides: array<chartGuide> = Array.fromInitializer(~length=6, (index: int): chartGuide => {
    let value: float = yMin +. Int.toFloat(index) /. 5. *. (yMax -. yMin)
    let y: float = yFor(value)
    {
      lineX1: marginLeft,
      lineY1: y,
      lineX2: width -. marginRight,
      lineY2: y,
      labelX: marginLeft -. 12.,
      labelY: y +. 4.,
      text: formatTemp(value),
      textAnchor: "end",
    }
  })

  let xGuides: array<chartGuide> = Array.fromInitializer(~length=9, (index: int): chartGuide => {
    let ms: float = startMs +. Int.toFloat(index) /. 8. *. (endMs -. startMs)
    let x: float = xFor(ms)
    {
      lineX1: x,
      lineY1: marginTop,
      lineX2: x,
      lineY2: height -. marginBottom,
      labelX: x,
      labelY: height -. marginBottom +. 24.,
      text: hourMinute(Date.fromTime(ms)),
      textAnchor: "middle",
    }
  })

  let points: array<chartPoint> = readings->Array.map((reading: reading): chartPoint => {
    cx: xForDate(reading.measuredAt),
    cy: yFor(reading.temperature),
  })

  {
    viewBox: `0 0 ${Float.toString(width)} ${Float.toString(height)}`,
    linePath,
    axisBottomY: height -. marginBottom,
    axisLeftX: marginLeft,
    axisRightX: width -. marginRight,
    axisTopY: marginTop,
    axisLabelX: `Hours (${timezoneLabel()})`,
    axisLabelY: "Temperature",
    axisLabelXPosX: width /. 2.,
    axisLabelXPosY: height -. 10.,
    axisLabelYPosX: 16.,
    axisLabelYPosY: height /. 2.,
    axisLabelYRotate: `rotate(-90 16 ${Float.toString(height /. 2.)})`,
    rects,
    yGuides,
    xGuides,
    points,
  }
}

let buildTimelineViewModel = (data: response): viewModel => {
  let readings: array<reading> =
    data.sections->Array.flatMap((section: section): array<reading> => section.temperatures)
  let title: string = `${capitalize(data.room)} temperature timeline`
  let subtitle: string = `${formatDateLabel(data.startDateTime)} to ${formatDateLabel(
      data.endDateTime,
    )}`
  let legend: array<legendItem> = legendFor(data.sections)

  if readings->Array.length == 0 {
    {
      chart: None,
      emptyMessage: Some("Aucune mesure de temperature n'a ete retournee pour cette periode."),
      legend,
      stats: [],
      status: "0 point de mesure charge.",
      title,
      subtitle,
    }
  } else {
    let sectionCount: int = switch data.sectionCount {
    | Some(count) if count > 0 => count
    | _ => data.sections->Array.length
    }
    {
      chart: Some(buildChart(data, readings)),
      emptyMessage: None,
      legend,
      stats: computeStats(readings),
      status: `${Int.toString(sectionCount)} mode section${sectionCount > 1 ? "s" : ""} loaded.`,
      title,
      subtitle,
    }
  }
}
