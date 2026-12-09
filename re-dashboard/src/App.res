@val external setInterval: (unit => unit, int) => int = "setInterval"
@val external clearInterval: int => unit = "clearInterval"
external asTimelineForm: {..} => TimelineHelpers.form = "%identity"

let readErrorMessage = (): string => "Impossible de contacter dashboard-api."

let pendingMatches = (pendingRoomId: option<string>, roomId: string): bool =>
  switch pendingRoomId {
  | Some(currentRoomId) => currentRoomId == roomId
  | None => false
  }

let logError = (context: string, error: exn): unit =>
  switch error {
  | Decode.DecodeError(message) => Console.error(`${context} : reponse inattendue (${message})`)
  | Http.HttpError(message) => Console.error(`${context} : ${message}`)
  | _ => Console.error2(context, error)
  }

let defaultTimelineFilters: TimelineHelpers.filters = TimelineHelpers.makeDefaultTimelineFilters()

@react.component
let make = (): React.element => {
  let apiBaseUrl: string = DashboardApi.getApiBaseUrl()
  let (rooms, setRooms) = React.useState((): array<DashboardApi.room> =>
    DashboardApi.createPlaceholderRooms()
  )
  let (isLoading, setIsLoading) = React.useState((): bool => true)
  let (errorMessage, setErrorMessage) = React.useState((): option<string> => None)
  let (pendingRoomId, setPendingRoomId) = React.useState((): option<string> => None)
  let (timelineLoading, setTimelineLoading) = React.useState((): bool => true)
  let (timelineSubmitPending, setTimelineSubmitPending) = React.useState((): bool => false)
  let (timelineError, setTimelineError) = React.useState((): option<string> => None)
  let (timelineViewModel, setTimelineViewModel) = React.useState((): option<
    TimelineHelpers.viewModel,
  > => None)

  let loadDashboard = (): unit => {
    DashboardApi.fetchDashboardRooms(apiBaseUrl)
    ->Promise.then((nextRooms: array<DashboardApi.room>): promise<unit> => {
      setRooms(_previous => nextRooms)
      setErrorMessage(_previous => None)
      setIsLoading(_previous => false)
      Promise.resolve()
    })
    ->Promise.catch((error: exn): promise<unit> => {
      logError("Chargement des pieces", error)
      setErrorMessage(_previous => Some(readErrorMessage()))
      setIsLoading(_previous => false)
      Promise.resolve()
    })
    ->ignore
  }

  let loadTimeline = (
    ~room: string,
    ~startDateTime: string,
    ~endDateTime: string,
    ~showButtonLoading: bool,
  ): unit => {
    setTimelineLoading(_previous => true)
    if showButtonLoading {
      setTimelineSubmitPending(_previous => true)
    }

    TimelineHelpers.fetchRoomTemperatureByMode(apiBaseUrl, room, startDateTime, endDateTime)
    ->Promise.then((response: TimelineHelpers.response): promise<unit> => {
      setTimelineViewModel(_previous => Some(TimelineHelpers.buildTimelineViewModel(response)))
      setTimelineError(_previous => None)
      setTimelineLoading(_previous => false)
      setTimelineSubmitPending(_previous => false)
      Promise.resolve()
    })
    ->Promise.catch((error: exn): promise<unit> => {
      logError("Chargement de la timeline", error)
      setTimelineError(_previous => Some("Impossible de charger l'historique de temperature."))
      setTimelineLoading(_previous => false)
      setTimelineSubmitPending(_previous => false)
      Promise.resolve()
    })
    ->ignore
  }

  React.useEffect0((): option<unit => unit> => {
    loadDashboard()
    loadTimeline(
      ~room=defaultTimelineFilters.room,
      ~startDateTime=defaultTimelineFilters.startDateTime,
      ~endDateTime=defaultTimelineFilters.endDateTime,
      ~showButtonLoading=false,
    )

    let intervalId: int = setInterval((): unit => {
      loadDashboard()
    }, 30000)

    Some(() => clearInterval(intervalId))
  })

  let applyTimelineFilters = (filters: TimelineHelpers.filters): unit => {
    loadTimeline(
      ~room=filters.room,
      ~startDateTime=filters.startDateTime,
      ~endDateTime=filters.endDateTime,
      ~showButtonLoading=true,
    )
  }

  let spinRoomStatus = (roomId: string, currentStatus: DashboardApi.status): unit => {
    setPendingRoomId(_previous => Some(roomId))

    DashboardApi.spinRadiatorStatus(apiBaseUrl, roomId, currentStatus)
    ->Promise.then((nextStatus: DashboardApi.status): promise<unit> => {
      setRooms((previousRooms: array<DashboardApi.room>): array<DashboardApi.room> => DashboardApi.replaceRoomStatus(previousRooms, roomId, nextStatus))
      setPendingRoomId(_previous => None)
      setErrorMessage(_previous => None)
      Promise.resolve()
    })
    ->Promise.catch((error: exn): promise<unit> => {
      logError("Changement de mode", error)
      setPendingRoomId(_previous => None)
      setErrorMessage(_previous => Some(readErrorMessage()))
      Promise.resolve()
    })
    ->ignore
  }

  let roomCards: array<React.element> =
    rooms
    ->Array.map((room: DashboardApi.room): React.element => {
      let roomId: string = room.id
      let status: DashboardApi.status = room.status
      let statusTone: string = DashboardApi.statusTone(status)
      let displayedElapsed: string =
        switch room.tsCreate {
        | Some(tsCreate) => DashboardApi.formatElapsed(tsCreate)
        | None => room.elapsedLabel
        }
      let isPending: bool = pendingMatches(pendingRoomId, roomId)
      let actionLabel: string = isPending ? "Mise a jour..." : "Changer le mode"

      <article key=roomId className="roomCard">
        <div className="roomCard__body">
          <div>
            <p className="roomCard__label">{room.label->React.string}</p>
            <div className="roomCard__temperatureLine">
              <span className="roomCard__temperature">
                {room.temperature->React.string}
              </span>
              <span className="roomCard__unit">{"°C"->React.string}</span>
            </div>
            <p className="roomCard__elapsed">
              {"Mise a jour "->React.string}
              <strong>{displayedElapsed->React.string}</strong>
            </p>
          </div>
          <div className="thermoIcon" ariaHidden=true>
            {"°"->React.string}
          </div>
        </div>

        <button
          className="roomCard__footer"
          disabled=isPending
          onClick={_event => spinRoomStatus(roomId, status)}>
          <div>
            <p className="roomCard__targetLabel">{"Temperature cible"->React.string}</p>
            <p className="roomCard__targetValue">
              {room.targetTemperature->React.string}
              <span className="roomCard__unit roomCard__unit--small">{"°C"->React.string}</span>
            </p>
          </div>
          <div className="roomCard__statusGroup">
            <span className={"statusDot statusDot--" ++ statusTone} />
            <span className={"statusText statusText--" ++ statusTone}>
              {status->DashboardApi.statusLabel->React.string}
            </span>
            <span className="roomCard__action">{actionLabel->React.string}</span>
          </div>
        </button>
      </article>
    })

  let timelineSection: React.element =
    switch timelineViewModel {
    | None =>
      <div className="timelineEmpty">
        {(
          timelineLoading ? "Chargement de l'historique..." : "Aucune donnee de timeline disponible."
        )->React.string}
      </div>
    | Some(viewModel) =>
      <section className="timelineCard">
        <div className="timelineCard__controls">
          <div className="timelineCard__copy">
            <p className="timelineCard__eyebrow">{"ClairDeLune"->React.string}</p>
            <h2>{"Temperature par mode radiateur"->React.string}</h2>
            <p>
              {"Explore l'evolution de la temperature dans une piece, coloree selon le mode actif du radiateur."
              ->React.string}
            </p>
          </div>

          <form
            className="timelineFilters"
            onSubmit={(event: ReactEvent.Form.t): unit => {
              event->ReactEvent.Form.preventDefault
              applyTimelineFilters(
                TimelineHelpers.readTimelineFilters(event->ReactEvent.Form.currentTarget->asTimelineForm),
              )
            }}>
            <label className="field">
              <span>{"Piece"->React.string}</span>
              <select
                name="room"
                defaultValue={defaultTimelineFilters.room}>
                <option value="bureau">{"Bureau"->React.string}</option>
                <option value="chambre">{"Chambre"->React.string}</option>
                <option value="salon">{"Salon"->React.string}</option>
                <option value="couloir">{"Couloir"->React.string}</option>
              </select>
            </label>

            <label className="field">
              <span>{"Debut"->React.string}</span>
              <input
                name="startDateTime"
                type_="datetime-local"
                step=60.
                defaultValue={defaultTimelineFilters.startDateTime}
              />
            </label>

            <label className="field">
              <span>{"Fin"->React.string}</span>
              <input
                name="endDateTime"
                type_="datetime-local"
                step=60.
                defaultValue={defaultTimelineFilters.endDateTime}
              />
            </label>

            <button className="primaryButton" type_="submit" disabled=timelineSubmitPending>
              {(
                timelineSubmitPending ? "Chargement..." : "Tracer la timeline"
              )->React.string}
            </button>
          </form>
        </div>

        <div className="timelineCard__panel">
          <div className="timelineMeta">
            <div>
              <h3>{viewModel.title->React.string}</h3>
              <p>{viewModel.subtitle->React.string}</p>
            </div>
            <div className="timelineLegend">
              {viewModel.legend
               ->Array.map((item: TimelineHelpers.legendItem): React.element =>
                 <span key={item.mode} className="timelineLegend__item">
                    <span
                     className={
                       "timelineLegend__swatch "
                       ++ TimelineHelpers.legendClassForTone(item.tone)
                     }
                   />
                   <span>{item.mode->React.string}</span>
                 </span>
               )
               ->React.array}
            </div>
          </div>

          <p className="timelineStatus">
            {switch timelineError {
            | Some(message) => message->React.string
            | None => viewModel.status->React.string
            }}
          </p>

          <div className="timelineHost">
            {switch viewModel.chart {
            | None =>
              <div className="timelineEmpty">
                {switch viewModel.emptyMessage {
                | Some(message) => message->React.string
                | None => "Aucune mesure disponible."->React.string
                }}
              </div>
            | Some(chartModel) =>
              <svg
                className="chartSvg"
                viewBox={chartModel.viewBox}
                role="img"
                ariaLabel="Temperature chart">
                <defs>
                  <linearGradient id="lineGlow" x1="0%" y1="0%" x2="100%" y2="0%">
                    <stop offset="0%" stopColor="#ffd7b0" />
                    <stop offset="100%" stopColor="#d36744" />
                  </linearGradient>
                </defs>

                <rect
                  x="0"
                  y="0"
                  width="1100"
                  height="520"
                  rx="18"
                  fill="rgba(10, 14, 18, 0.18)"
                />

                {chartModel.rects
                 ->Array.mapWithIndex((item: TimelineHelpers.chartRect, index: int): React.element =>
                   <rect
                     key={"rect-" ++ Int.toString(index)}
                     x={item.x->Float.toString}
                     y={item.y->Float.toString}
                     width={item.width->Float.toString}
                     height={item.height->Float.toString}
                     fill={item.fill}
                   />
                 )
                 ->React.array}

                {chartModel.yGuides
                 ->Array.mapWithIndex((guide: TimelineHelpers.chartGuide, index: int): React.element =>
                   <React.Fragment key={"yg-" ++ Int.toString(index)}>
                     <line
                       x1={guide.lineX1->Float.toString}
                       y1={guide.lineY1->Float.toString}
                       x2={guide.lineX2->Float.toString}
                       y2={guide.lineY2->Float.toString}
                       stroke="rgba(245, 237, 226, 0.14)"
                       strokeWidth="1"
                     />
                     <text
                       x={guide.labelX->Float.toString}
                       y={guide.labelY->Float.toString}
                       className="gridLabel"
                       textAnchor={guide.textAnchor}>
                       {guide.text->React.string}
                     </text>
                   </React.Fragment>
                 )
                 ->React.array}

                {chartModel.xGuides
                 ->Array.mapWithIndex((guide: TimelineHelpers.chartGuide, index: int): React.element =>
                   <React.Fragment key={"xg-" ++ Int.toString(index)}>
                     <line
                       x1={guide.lineX1->Float.toString}
                       y1={guide.lineY1->Float.toString}
                       x2={guide.lineX2->Float.toString}
                       y2={guide.lineY2->Float.toString}
                       stroke="rgba(245, 237, 226, 0.14)"
                       strokeWidth="1"
                     />
                     <text
                       x={guide.labelX->Float.toString}
                       y={guide.labelY->Float.toString}
                       className="tickLabel"
                       textAnchor={guide.textAnchor}>
                       {guide.text->React.string}
                     </text>
                   </React.Fragment>
                 )
                 ->React.array}

                <line
                  x1={chartModel.axisLeftX->Float.toString}
                  y1={chartModel.axisBottomY->Float.toString}
                  x2={chartModel.axisRightX->Float.toString}
                  y2={chartModel.axisBottomY->Float.toString}
                  stroke="rgba(247, 241, 232, 0.36)"
                />
                <line
                  x1={chartModel.axisLeftX->Float.toString}
                  y1={chartModel.axisTopY->Float.toString}
                  x2={chartModel.axisLeftX->Float.toString}
                  y2={chartModel.axisBottomY->Float.toString}
                  stroke="rgba(247, 241, 232, 0.36)"
                />

                <path
                  d={chartModel.linePath}
                  fill="none"
                  stroke="url(#lineGlow)"
                  strokeWidth="4"
                  strokeLinejoin="round"
                  strokeLinecap="round"
                />

                {chartModel.points
                 ->Array.mapWithIndex((point: TimelineHelpers.chartPoint, index: int): React.element =>
                   <circle
                     key={"pt-" ++ Int.toString(index)}
                     cx={point.cx->Float.toString}
                     cy={point.cy->Float.toString}
                     r="4"
                     fill="#fff6ec"
                     stroke="#d36744"
                     strokeWidth="2"
                   />
                 )
                 ->React.array}

                <text
                  x={chartModel.axisLabelXPosX->Float.toString}
                  y={chartModel.axisLabelXPosY->Float.toString}
                  className="axisLabel"
                  textAnchor="middle">
                  {chartModel.axisLabelX->React.string}
                </text>
                <text
                  x={chartModel.axisLabelYPosX->Float.toString}
                  y={chartModel.axisLabelYPosY->Float.toString}
                  className="axisLabel"
                  transform={chartModel.axisLabelYRotate}
                  textAnchor="middle">
                  {chartModel.axisLabelY->React.string}
                </text>
              </svg>
            }}
          </div>

          <div className="timelineStats">
            {viewModel.stats
             ->Array.map((item: TimelineHelpers.statItem): React.element =>
               <div key={item.label} className="timelineStatCard">
                 <span>{item.label->React.string}</span>
                 <strong>{item.value->React.string}</strong>
               </div>
             )
             ->React.array}
          </div>
        </div>
      </section>
    }

  <main className="dashboardPage">
    <section className="hero">
      <div>
        <p className="eyebrow">{"re-dashboard"->React.string}</p>
        <h1>{"Dashboard chauffage"->React.string}</h1>
        <p className="lead">
          {"Le dashboard principal conserve la vue temps reel et integre maintenant l'ecran d'analyse type ClairDeLune."
          ->React.string}
        </p>
      </div>
      <div className="hero__meta">
        <span className="badge">
          {(isLoading ? "Chargement..." : "Synchro toutes les 30 s")->React.string}
        </span>
        <span className="badge badgeAlt">{apiBaseUrl->React.string}</span>
      </div>
    </section>

    {switch errorMessage {
    | Some(message) =>
      <section className="alert">
        <strong>{"Connexion API"->React.string}</strong>
        <span>{message->React.string}</span>
      </section>
    | None => React.null
    }}

    <section className="roomGrid">{roomCards->React.array}</section>
    {timelineSection}
  </main>
}
