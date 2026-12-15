package com.parallax.receiver.domain.service

import com.parallax.receiver.core.config.USB_CONTROL_PORT
import android.view.Surface
import com.parallax.receiver.core.control.ControlClient
import com.parallax.receiver.core.logging.Logger
import com.parallax.receiver.core.logging.LoggerProvider
import com.parallax.receiver.core.streaming.H264StreamReceiver
import com.parallax.receiver.dal.local.SettingsStore
import com.parallax.receiver.domain.model.MonitorPanelState
import com.parallax.receiver.domain.model.MonitorMode
import com.parallax.receiver.domain.model.StreamConfig
import com.parallax.receiver.domain.model.StreamState
import com.parallax.receiver.domain.model.UiState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.isActive

class StreamSessionService(
    private val coroutineScope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO.limitedParallelism(1)),
    private val connectionDelayMillis: Long = 750L,
    private val settingsStore: SettingsStore,
    private val streamReceiver: H264StreamReceiver = H264StreamReceiver(),
    private val logger: Logger = LoggerProvider.logger,
    initialConfig: StreamConfig = StreamConfig(
        host = settingsStore.getHost(),
        streamPort = settingsStore.getStreamPort(),
        controlPort = settingsStore.getControlPort(),
        scale = settingsStore.getScale(),
        viewMode = settingsStore.getViewMode(),
        accessPin = settingsStore.getAccessPin(),
        pairingToken = settingsStore.getPairingToken(),
    ),
) {
    private var controlClient: ControlClient = ControlClient(
        pairingToken = resolvePairingToken(initialConfig),
        logger = logger,
    )
    private val mutableState = MutableStateFlow(
        UiState(
            config = initialConfig,
            streamState = StreamState(StreamState.Status.Idle),
            pairingToken = initialConfig.pairingToken,
            controlPort = initialConfig.controlPort,
            statsOverlayEnabled = settingsStore.getStatsOverlayEnabled(),
        ),
    )
    private var connectionJob: Job? = null
    private var renderSurface: Surface? = null
    private val extraRenderSurfaces = mutableMapOf<Int, Surface>()
    private val extraReceivers = mutableMapOf<Int, H264StreamReceiver>()
    private val extraReceiverGenerations = mutableMapOf<Int, Long>()
    private var pendingStartConfig: StreamConfig? = null
    private var controlSession: ControlClient.ControlSession? = null
    private var heartbeatJob: Job? = null
    private val ownedStreams = OwnedStreams()
    // Session-local bindings prevent one client from stopping or detaching another client's stream.
    private val physicalMonitorStreams = mutableMapOf<String, Int>()
    private var resumeOnSurfaceAvailable: Boolean = false
    private var sessionGeneration = 0L
    private var primaryReceiverGeneration = 0L

    val uiState: StateFlow<UiState> = mutableState.asStateFlow()

    init {
        streamReceiver.setOnVideoDimensionsDetected { dimensions ->
            mutableState.update { current ->
                if (current.videoDimensions == dimensions) {
                    current
                } else {
                    current.copy(videoDimensions = dimensions)
                }
            }
        }
    }

    fun startStream(config: StreamConfig) {
        coroutineScope.launch { handleStartStream(config) }
    }

    private fun handleStartStream(config: StreamConfig) {
        connectionJob?.cancel()
        sessionGeneration++
        primaryReceiverGeneration++
        resumeOnSurfaceAvailable = false
        streamReceiver.stop()
        stopAllExtraReceivers()
        stopControlSession()
        pendingStartConfig = config
        logger.info(
            TAG,
            "Start stream requested",
            mapOf(
                "host" to config.host,
                "controlPort" to config.controlPort,
                "streamPort" to config.streamPort,
            ),
        )
        appendDebugLog("info", "Start requested: ${config.host}:${config.controlPort} (udp ${config.streamPort})")
        mutableState.update { current ->
            current.copy(
                config = config,
                streamState = StreamState(StreamState.Status.Connecting),
                pairingToken = config.pairingToken,
                controlPort = config.controlPort,
                videoDimensions = null,
                receiverRunning = false,
                receiverStats = emptyMap(),
                monitorPanels = emptyList(),
                monitorMode = MonitorMode.Unknown,
                availablePhysicalMonitors = 0,
            )
        }
        connectionJob = coroutineScope.launch {
            delay(connectionDelayMillis)
            val surface = renderSurface
            if (surface != null && mutableState.value.streamState.status == StreamState.Status.Connecting) {
                val sessionReady = openControlSession(config)
                if (!sessionReady) {
                    return@launch
                }
                if (!ensureStreamStarted(1)) {
                    return@launch
                }
                startReceiver(config, surface)
                refreshTopologyIfPossible()
                pendingStartConfig = null
            }
        }
    }

    fun stopStream() {
        coroutineScope.launch { handleStopStream() }
    }

    private fun handleStopStream() {
        connectionJob?.cancel()
        sessionGeneration++
        primaryReceiverGeneration++
        resumeOnSurfaceAvailable = false
        streamReceiver.stop()
        stopAllExtraReceivers()
        stopControlSession()
        pendingStartConfig = null
        mutableState.update { current ->
            current.copy(
                streamState = StreamState(StreamState.Status.Idle),
                videoDimensions = null,
                receiverRunning = false,
                receiverStats = emptyMap(),
                monitorPanels = emptyList(),
                monitorMode = MonitorMode.Unknown,
                availablePhysicalMonitors = 0,
            )
        }
        appendDebugLog("info", "Stream stopped by user.")
    }

    fun setRenderSurface(streamId: Int, surface: Surface) {
        coroutineScope.launch { handleSetRenderSurface(streamId, surface) }
    }

    private fun handleSetRenderSurface(streamId: Int, surface: Surface) {
        if (streamId != 1) {
            if (extraRenderSurfaces.put(streamId, surface) !== surface) {
                extraReceivers.remove(streamId)?.stop()
            }
            reconcileExtraReceivers(mutableState.value.config)
            return
        }
        if (renderSurface !== surface && streamReceiver.isRunning()) {
            primaryReceiverGeneration++
            streamReceiver.stop()
        }
        renderSurface = surface
        if (streamReceiver.isRunning()) {
            return
        }
        val config = pendingStartConfig ?: mutableState.value.config
        if (resumeOnSurfaceAvailable) {
            resumeOnSurfaceAvailable = false
            if (controlSession == null) {
                val sessionReady = openControlSession(config)
                if (!sessionReady) {
                    return
                }
            }
            startReceiver(config, surface)
            pendingStartConfig = null
            return
        }
        when (mutableState.value.streamState.status) {
            StreamState.Status.Idle -> Unit
            StreamState.Status.Connecting -> {
                connectionJob?.cancel()
                if (controlSession == null) {
                    val sessionReady = openControlSession(config)
                    if (!sessionReady) {
                        return
                    }
                }
                if (!ensureStreamStarted(1)) {
                    return
                }
                startReceiver(config, surface)
                refreshTopologyIfPossible()
                pendingStartConfig = null
            }
            StreamState.Status.Streaming -> {
                if (controlSession == null) {
                    val sessionReady = openControlSession(config)
                    if (!sessionReady) {
                        return
                    }
                }
                if (!ensureStreamStarted(1)) {
                    return
                }
                startReceiver(config, surface)
                refreshTopologyIfPossible()
            }
            StreamState.Status.Error -> Unit
        }
    }

    fun clearRenderSurface(streamId: Int, surface: Surface) {
        coroutineScope.launch { handleClearRenderSurface(streamId, surface) }
    }

    private fun handleClearRenderSurface(streamId: Int, surface: Surface) {
        if (streamId != 1) {
            if (extraRenderSurfaces[streamId] !== surface) return
            extraRenderSurfaces.remove(streamId)
            extraReceivers.remove(streamId)?.stop()
            updateReceiverRunningState()
            return
        }
        if (renderSurface !== surface) return
        renderSurface = null
        val currentStatus = mutableState.value.streamState.status
        val shouldResumeOnSurface = currentStatus == StreamState.Status.Streaming ||
            currentStatus == StreamState.Status.Connecting
        resumeOnSurfaceAvailable = shouldResumeOnSurface
        primaryReceiverGeneration++
        streamReceiver.stop()
        updateReceiverRunningState()
        if (shouldResumeOnSurface) {
            return
        }
        stopControlSession()
    }

    fun setScale(scale: Float) {
        mutableState.update { current ->
            current.copy(config = current.config.copy(scale = scale))
        }
    }

    fun setViewMode(viewMode: String) {
        mutableState.update { current ->
            current.copy(config = current.config.copy(viewMode = viewMode))
        }
    }

    fun setHost(host: String) {
        mutableState.update { current ->
            current.copy(config = current.config.copy(host = host))
        }
    }

    fun setStreamPort(port: Int) {
        mutableState.update { current ->
            current.copy(config = current.config.copy(streamPort = port))
        }
    }

    fun setControlPort(port: Int) {
        mutableState.update { current ->
            current.copy(config = current.config.copy(controlPort = port), controlPort = port)
        }
    }

    fun setAccessPin(accessPin: String) {
        mutableState.update { current ->
            current.copy(config = current.config.copy(accessPin = accessPin))
        }
    }

    fun setPairingToken(pairingToken: String) {
        settingsStore.setPairingToken(pairingToken)
        val updatedConfig = mutableState.value.config.copy(pairingToken = pairingToken)
        controlClient = ControlClient(pairingToken = resolvePairingToken(updatedConfig), logger = logger)
        mutableState.update { current ->
            current.copy(
                config = updatedConfig,
                pairingToken = updatedConfig.pairingToken,
                controlPort = updatedConfig.controlPort,
            )
        }
    }

    fun setStatsOverlayEnabled(enabled: Boolean) {
        settingsStore.setStatsOverlayEnabled(enabled)
        mutableState.update { current ->
            current.copy(statsOverlayEnabled = enabled)
        }
    }

    fun refreshTopology() {
        runTopologyCommand("Topology refreshed.") { session ->
            syncTopology(session, "Topology refreshed.")
        }
    }

    fun requestAddMonitor() {
        runTopologyCommand("Monitor added.") { session ->
            val displays = topologyStep("listDisplays", session) { session.listDisplays() }
            if (PhysicalMonitorTopology.isMac(displays)) {
                require(session === controlSession && 1 in ownedStreams.all()) { "Connect the primary stream before adding a physical monitor." }
                val streams = topologyStep("listStreams", session) { session.listStreams() }
                val selected = PhysicalMonitorTopology.available(displays, streams, physicalMonitorStreams).firstOrNull()
                    ?: throw IllegalStateException("No available secondary physical display. Extend the Mac desktop and refresh.")
                val slot = PhysicalMonitorTopology.freeSlot(streams, physicalMonitorStreams)
                    ?: throw IllegalStateException("Maximum of ${MAX_STREAMS - 1} extra monitors reached.")
                val primary = displays.physical.firstOrNull { it.primary && it.connected && it.id.startsWith(PhysicalMonitorTopology.PREFIX) }
                    ?: throw IllegalStateException("The primary Mac display is unavailable.")
                session.setStreamConfig(streamId = slot, displayId = selected.id)
                try {
                    session.startStream(slot)
                } catch (error: Exception) {
                    try { session.setStreamConfig(streamId = slot, displayId = primary.id) } catch (_: Exception) { }
                    throw error
                }
                physicalMonitorStreams[selected.id] = slot
                ownedStreams.started(slot)
                syncTopology(session, "Monitor ${selected.name} added.")
                return@runTopologyCommand
            }
            val occupiedSlots = displays.virtual.mapNotNull { parseStreamIdFromDisplayId(it.id) }.toSet()
            // stream 1 is reserved for the primary panel; virtual additions start at stream 2.
            val slot = (2..MAX_STREAMS).firstOrNull { it !in occupiedSlots }
                ?: throw IllegalStateException("Maximum of ${MAX_STREAMS - 1} extra monitors reached.")
            val displayId = "prlx-v$slot"
            val rightMost = (
                displays.physical.maxOfOrNull { it.x + it.width } ?: 0
                ).coerceAtLeast(displays.virtual.maxOfOrNull { it.x + it.width } ?: 0)
            topologyStep("addVirtualDisplay($displayId)", session) {
                session.addVirtualDisplay(
                    id = displayId,
                    width = DEFAULT_MONITOR_WIDTH,
                    height = DEFAULT_MONITOR_HEIGHT,
                    x = rightMost,
                    y = 0,
                )
            }
            val startMessage = topologyStep("configureAndStartMonitor($displayId)", session) {
                configureAndStartMonitor(session, displayId)
            }
            topologyStep("syncTopology", session) {
                syncTopology(session, startMessage ?: "Monitor $displayId added.")
            }
        }
    }

    fun requestRemoveMonitor(displayId: String) {
        if (displayId.isBlank()) {
            return
        }
        runTopologyCommand("Monitor removed.") { session ->
            if (displayId.startsWith(PhysicalMonitorTopology.PREFIX)) {
                require(session === controlSession) { "Connect the primary stream before changing physical monitors." }
                val displays = session.listDisplays()
                val primary = displays.physical.firstOrNull { it.primary && it.connected && it.id.startsWith(PhysicalMonitorTopology.PREFIX) }
                    ?: throw IllegalStateException("The primary Mac display is unavailable.")
                val slot = PhysicalMonitorTopology.assignedSlot(displayId, physicalMonitorStreams)
                PhysicalMonitorTopology.detach(displayId, physicalMonitorStreams, session.listStreams(), primary.id,
                    stop = { id -> session.stopStream(id); ownedStreams.stopped(id) },
                    reassign = { id, primaryId -> session.setStreamConfig(streamId = id, displayId = primaryId) },
                )
                ownedStreams.stopped(slot)
                syncTopology(session, "Monitor detached.")
                return@runTopologyCommand
            }
            val streams = topologyStep("listStreams", session) { session.listStreams() }
            val virtualSlot = parseStreamIdFromDisplayId(displayId)?.takeIf { it in 2..MAX_STREAMS }
                ?: throw IllegalArgumentException("An extra virtual monitor is required.")
            val attached = streams.firstOrNull { it.displayId == displayId && it.running && it.streamId == virtualSlot }
            if (attached != null) {
                topologyStep("stopStream(${attached.streamId})", session) { session.stopStream(attached.streamId) }
                if (session === controlSession) ownedStreams.stopped(attached.streamId)
            }
            topologyStep("removeVirtualDisplay($displayId)", session) { session.removeVirtualDisplay(displayId) }
            topologyStep("syncTopology", session) { syncTopology(session, "Monitor $displayId removed.") }
        }
    }

    fun requestStartMonitor(displayId: String) {
        if (displayId.isBlank()) {
            return
        }
        runTopologyCommand("Monitor started.") { session ->
            if (displayId.startsWith(PhysicalMonitorTopology.PREFIX)) {
                require(session === controlSession && 1 in ownedStreams.all()) { "Connect the primary stream before starting a physical monitor." }
                val slot = PhysicalMonitorTopology.assignedSlot(displayId, physicalMonitorStreams)
                val available = session.listDisplays().physical.any { it.id == displayId && it.connected && !it.primary && it.width > 0 && it.height > 0 }
                require(available) { "This physical display is no longer available." }
                val stream = session.listStreams().firstOrNull { it.streamId == slot }
                require(stream == null || stream.displayId == displayId) { "Monitor stream configuration changed; refresh and retry." }
                if (stream?.running != true) { session.setStreamConfig(streamId = slot, displayId = displayId); session.startStream(slot); ownedStreams.started(slot) }
                syncTopology(session, "Monitor started.")
                return@runTopologyCommand
            }
            val status = topologyStep("configureAndStartMonitor($displayId)", session) {
                configureAndStartMonitor(session, displayId)
            }
            topologyStep("syncTopology", session) { syncTopology(session, status ?: "Monitor $displayId started.") }
        }
    }

    fun requestStopMonitor(displayId: String) {
        if (displayId.isBlank()) {
            return
        }
        runTopologyCommand("Monitor stopped.") { session ->
            if (displayId.startsWith(PhysicalMonitorTopology.PREFIX)) {
                require(session === controlSession) { "Connect the primary stream before changing physical monitors." }
                val slot = PhysicalMonitorTopology.assignedSlot(displayId, physicalMonitorStreams)
                val stream = session.listStreams().firstOrNull { it.streamId == slot }
                require(stream == null || stream.displayId == displayId) { "Monitor stream configuration changed; refresh and retry." }
                if (stream?.running == true) session.stopStream(slot)
                ownedStreams.stopped(slot)
                syncTopology(session, "Monitor stopped.")
                return@runTopologyCommand
            }
            topologyStep("stopMonitorByDisplay($displayId)", session) { stopMonitorByDisplay(session, displayId) }
            topologyStep("syncTopology", session) { syncTopology(session, "Monitor $displayId stopped.") }
        }
    }

    private fun startReceiver(config: StreamConfig, surface: Surface) {
        try {
            val generation = sessionGeneration
            val receiverGeneration = ++primaryReceiverGeneration
            mutableState.update { it.copy(streamState = StreamState(StreamState.Status.Connecting)) }
            streamReceiver.start(config.streamPort, surface, streamId = 1L, cable = config.host == "127.0.0.1" && config.controlPort == USB_CONTROL_PORT, security = requireNotNull(controlSession) { "Secure control session required" }.videoSecurity, onFirstFrame = {
                coroutineScope.launch {
                    if (generation == sessionGeneration && receiverGeneration == primaryReceiverGeneration && renderSurface === surface) {
                        mutableState.update { current ->
                            if (current.streamState.status == StreamState.Status.Connecting) {
                                current.copy(streamState = StreamState(StreamState.Status.Streaming))
                            } else current
                        }
                    }
                }
            }, onStats = { stats ->
                coroutineScope.launch {
                    if (generation == sessionGeneration && receiverGeneration == primaryReceiverGeneration && renderSurface === surface) {
                        mutableState.update { it.copy(receiverStats = it.receiverStats + (1 to stats)) }
                    }
                }
            }) { reason ->
                coroutineScope.launch {
                    if (generation == sessionGeneration && receiverGeneration == primaryReceiverGeneration && renderSurface === surface) {
                        streamReceiver.stop()
                        stopFailedStream(1)
                        mutableState.update { it.copy(streamState = StreamState(StreamState.Status.Error, reason)) }
                        updateReceiverRunningState()
                    }
                }
            }
            reconcileExtraReceivers(config)
            updateReceiverRunningState()
        } catch (e: Exception) {
            logger.error(
                TAG,
                "Failed to start stream receiver",
                mapOf("error" to e.message, "exception" to e),
            )
            mutableState.update { current ->
                current.copy(
                    streamState = StreamState(
                        StreamState.Status.Error,
                        e.message ?: "Failed to start stream receiver.",
                    ),
                    receiverRunning = false,
                )
            }
        }
    }

    private fun startExtraReceiver(streamId: Int, config: StreamConfig, surface: Surface) {
        val receiver = extraReceivers.getOrPut(streamId) { H264StreamReceiver() }
        val port = streamPortFor(streamId, config.streamPort)
        val generation = sessionGeneration
        val receiverGeneration = (extraReceiverGenerations[streamId] ?: 0) + 1
        extraReceiverGenerations[streamId] = receiverGeneration
        receiver.start(port, surface, streamId = streamId.toLong(), cable = config.host == "127.0.0.1" && config.controlPort == USB_CONTROL_PORT, security = requireNotNull(controlSession) { "Secure control session required" }.videoSecurity, onStats = { stats ->
            coroutineScope.launch {
                if (generation == sessionGeneration && extraReceiverGenerations[streamId] == receiverGeneration && extraRenderSurfaces[streamId] === surface) {
                    mutableState.update { it.copy(receiverStats = it.receiverStats + (streamId to stats)) }
                }
            }
        }) { reason ->
            coroutineScope.launch {
                if (generation == sessionGeneration && extraReceiverGenerations[streamId] == receiverGeneration && extraRenderSurfaces[streamId] === surface) {
                    extraReceivers.remove(streamId)?.stop()
                    stopFailedStream(streamId)
                    mutableState.update { state -> state.copy(
                        topologyStatus = "Monitor $streamId: $reason",
                        monitorPanels = state.monitorPanels.map { if (it.streamId == streamId) it.copy(running = false, lastError = reason) else it },
                    ) }
                    updateReceiverRunningState()
                }
            }
        }
    }

    private fun openControlSession(config: StreamConfig): Boolean {
        if (controlSession != null) {
            return true
        }
        return try {
            val pairingToken = resolvePairingToken(config)
            logger.info(
                TAG,
                "Opening control session",
                mapOf(
                    "host" to config.host,
                    "controlPort" to config.controlPort,
                    "streamPort" to config.streamPort,
                ),
            )
            controlClient = ControlClient(pairingToken = pairingToken, logger = logger)
            val session = controlClient.openSession(
                config.host,
                config.controlPort,
                config.streamPort,
            )
            controlSession = session
            startHeartbeat(session)
            appendDebugLog("info", "Control session connected: ${config.host}:${config.controlPort}", session)
            true
        } catch (e: Exception) {
            logger.error(
                TAG,
                "Failed to open control session",
                mapOf("error" to e.message, "exception" to e),
            )
            mutableState.update { current ->
                if (current.receiverRunning) {
                    current.copy(topologyStatus = "Control session lost: ${e.message ?: "unknown"}")
                } else {
                    current.copy(
                        streamState = StreamState(
                            StreamState.Status.Error,
                            e.message ?: "Failed to open control session.",
                        ),
                    )
                }
            }
            appendDebugLog("error", "Control session error: ${e.message ?: "unknown"}")
            false
        }
    }

    private fun startHeartbeat(session: ControlClient.ControlSession) {
        heartbeatJob?.cancel()
        heartbeatJob = CoroutineScope(SupervisorJob() + Dispatchers.IO).launch {
            try {
                while (kotlinx.coroutines.currentCoroutineContext().isActive) {
                    delay(HEARTBEAT_INTERVAL_MS)
                    session.ping()
                }
            } catch (error: Exception) {
                if (error is kotlinx.coroutines.CancellationException) return@launch
                coroutineScope.launch {
                    if (controlSession === session) {
                        sessionGeneration++
                        primaryReceiverGeneration++
                        resetControlSession()
                        streamReceiver.stop()
                        stopAllExtraReceivers()
                        mutableState.update { it.copy(streamState = StreamState(StreamState.Status.Error, "Control connection lost"), receiverRunning = false) }
                    }
                }
            }
        }
    }

    private fun stopFailedStream(streamId: Int) {
        val session = controlSession
        try {
            ownedStreams.fail(streamId, stop = { id ->
                try {
                    session?.stopStream(id)
                } catch (error: ControlClient.ControlOperationException) {
                    // The host can report that this worker already failed or exited;
                    // the remaining workers on this healthy control session stay alive.
                    logger.warn(TAG, "Host reported failed stream stopped", mapOf("streamId" to id, "error" to error.message))
                }
            }, closeWhenEmpty = { resetControlSession() })
        } catch (error: Exception) {
            logger.warn(TAG, "Failed to stop failed stream", mapOf("streamId" to streamId, "error" to error.message))
            // Losing the control channel means individual ownership can no longer be managed.
            sessionGeneration++
            primaryReceiverGeneration++
            resetControlSession()
            streamReceiver.stop()
            stopAllExtraReceivers()
            mutableState.update { it.copy(streamState = StreamState(StreamState.Status.Error, "Control connection lost"), receiverRunning = false) }
        }
    }

    private fun stopControlSession() {
        physicalMonitorStreams.clear()
        val session = controlSession ?: return
        controlSession = null
        heartbeatJob?.cancel()
        heartbeatJob = null
        try {
            for (streamId in ownedStreams.all()) {
                try { session.stopStream(streamId) } catch (_: Exception) { /* Closing the session also releases its workers. */ }
            }
        } finally {
            ownedStreams.clear()
            session.close()
            stopAllExtraReceivers()
            updateReceiverRunningState()
        }
    }

    private fun resetControlSession() {
        physicalMonitorStreams.clear()
        heartbeatJob?.cancel()
        heartbeatJob = null
        val session = controlSession
        controlSession = null
        ownedStreams.clear()
        try { session?.close() } catch (_: Exception) { /* Best effort cleanup. */ }
    }

    private fun ensureStreamStarted(streamId: Int): Boolean {
        val session = controlSession ?: return false
        return try {
            session.startStream(streamId)
            ownedStreams.started(streamId)
            true
        } catch (e: Exception) {
            logger.error(
                TAG,
                "Failed to start stream on host",
                mapOf("streamId" to streamId, "error" to e.message, "exception" to e),
            )
            if (ownedStreams.all().isEmpty()) resetControlSession()
            mutableState.update { current ->
                current.copy(
                    streamState = StreamState(
                        StreamState.Status.Error,
                        e.message ?: "Failed to start stream on host.",
                    ),
                )
            }
            false
        }
    }

    private fun runTopologyCommand(successStatus: String, command: (ControlClient.ControlSession) -> Unit) {
        if (mutableState.value.topologyBusy) {
            return
        }
        mutableState.update { current ->
            current.copy(topologyBusy = true, topologyStatus = "Applying monitor topology...")
        }
        appendDebugLog("info", "Topology: applying command...")
        coroutineScope.launch {
            val config = mutableState.value.config
            var recoveredOnce = false
            while (true) {
                val session = try {
                    controlSession ?: openTransientControlSession(config)
                } catch (e: Exception) {
                    logger.warn(
                        TAG,
                        "Failed to open transient control session",
                        mapOf("error" to e.message, "exception" to e),
                    )
                    mutableState.update { current ->
                        current.copy(
                            topologyBusy = false,
                            topologyStatus = e.message ?: "Failed to open control session.",
                        )
                    }
                    appendDebugLog("error", "Topology: open session failed: ${e.message ?: "unknown"}")
                    return@launch
                }
                try {
                    appendDebugLog("debug", "Topology: transient control session connected", session)
                    command(session)
                    reconcileExtraReceivers(config)
                    mutableState.update { current ->
                        current.copy(topologyBusy = false, topologyStatus = successStatus)
                    }
                    appendDebugLog("info", "Topology: success ($successStatus)")
                    return@launch
                } catch (e: Exception) {
                    val recoverable = isRecoverableControlError(e)
                    if (recoverable && !recoveredOnce) {
                        recoveredOnce = true
                        logger.warn(
                            TAG,
                            "Topology command failed on stale control session; retrying",
                            mapOf("error" to e.message, "exception" to e),
                        )
                        mutableState.update { current ->
                            current.copy(topologyBusy = true, topologyStatus = "Reconnecting to host...")
                        }
                        appendDebugLog("warn", "Topology: recoverable error (${e.message}); retrying...", session)
                        continue
                    }
                    logger.warn(
                        TAG,
                        "Monitor topology command failed",
                        mapOf("error" to e.message, "exception" to e),
                    )
                    mutableState.update { current ->
                        current.copy(
                            topologyBusy = false,
                            topologyStatus = e.message ?: "Topology command failed.",
                        )
                    }
                    appendDebugLog("error", "Topology failed: ${e.message ?: "unknown"}", session)
                    return@launch
                } finally {
                    try {
                        if (session !== controlSession) session.close()
                    } catch (_: Exception) {
                        // best effort
                    }
                }
            }
        }
    }

    private fun syncTopology(session: ControlClient.ControlSession, status: String?) {
        val displays = session.listDisplays()
        val streams = session.listStreams()
        val isMac = PhysicalMonitorTopology.isMac(displays)
        if (isMac) {
            val physicalById = displays.physical.associateBy { it.id }
            val streamsById = streams.associateBy { it.streamId }
            val panels = physicalMonitorStreams.entries.sortedBy { it.value }.mapNotNull { (id, slot) ->
                if (slot !in 2..MAX_STREAMS) return@mapNotNull null
                val display = physicalById[id]
                // Never associate a reassigned slot with another display.
                val stream = streamsById[slot]?.takeIf { it.displayId == id }
                MonitorPanelState(
                    streamId = slot, displayId = id,
                    width = stream?.width?.takeIf { it > 0 } ?: display?.width ?: 0,
                    height = stream?.height?.takeIf { it > 0 } ?: display?.height ?: 0,
                    x = display?.x ?: 0, y = display?.y ?: 0,
                    running = stream?.running ?: false, fps = stream?.fps ?: 0f,
                    bitrateKbps = stream?.bitrateKbps ?: 0,
                    lastError = stream?.lastError ?: if (display == null || !display.connected) "Physical display is no longer available." else null,
                    isPhysical = true,
                )
            }
            mutableState.update { current -> current.copy(
                monitorPanels = panels, monitorMode = MonitorMode.Physical,
                availablePhysicalMonitors = PhysicalMonitorTopology.available(displays, streams, physicalMonitorStreams).size,
                topologyStatus = status,
            ) }
            reconcileExtraReceivers(mutableState.value.config)
            return
        }
        val streamsByDisplay = streams.associateBy { it.displayId }
        val streamsById = streams.associateBy { it.streamId }
        val panels = displays.virtual
            .filter { it.enabled }
            .sortedBy { it.x }
            .mapNotNull { display ->
                val inferredStreamId = parseStreamIdFromDisplayId(display.id) ?: 1
                if (inferredStreamId == 1) {
                    // stream 1 is the primary panel; skip legacy virtual mapping on v1
                    return@mapNotNull null
                }
                // Prefer stream-id mapping (v1 -> stream 1, v2 -> stream 2, ...),
                // fallback to display-id mapping for hosts that already report it.
                val stream = streamsById[inferredStreamId] ?: streamsByDisplay[display.id]
                MonitorPanelState(
                    streamId = stream?.streamId ?: inferredStreamId,
                    displayId = display.id,
                    width = stream?.width?.takeIf { it > 0 } ?: display.width,
                    height = stream?.height?.takeIf { it > 0 } ?: display.height,
                    x = display.x,
                    y = display.y,
                    running = stream?.running ?: false,
                    fps = stream?.fps ?: 0f,
                    bitrateKbps = stream?.bitrateKbps ?: 0,
                    lastError = stream?.lastError,
                )
            }

        mutableState.update { current ->
            current.copy(
                monitorPanels = panels,
                monitorMode = MonitorMode.Virtual,
                availablePhysicalMonitors = 0,
                topologyStatus = status,
            )
        }
        reconcileExtraReceivers(mutableState.value.config)
    }

    private fun parseStreamIdFromDisplayId(displayId: String): Int? {
        val suffix = displayId.removePrefix("prlx-v")
        if (suffix == displayId) return null
        return suffix.toIntOrNull()
    }

    private fun refreshTopologyIfPossible() {
        val session = controlSession ?: return
        try {
            syncTopology(session, null)
            reconcileExtraReceivers(mutableState.value.config)
        } catch (e: Exception) {
            logger.warn(TAG, "Failed to refresh topology", mapOf("error" to e.message, "exception" to e))
        }
    }

    private fun configureAndStartMonitor(
        session: ControlClient.ControlSession,
        displayId: String,
    ): String? {
        val streamId = parseStreamIdFromDisplayId(displayId)?.takeIf { it in 2..MAX_STREAMS }
            ?: throw IllegalArgumentException("An extra monitor stream ID is required.")
        val attached = session.listStreams().firstOrNull { it.displayId == displayId }
        if (attached?.running == true) {
            return "Monitor $displayId already running."
        }
        session.setStreamConfig(streamId = streamId, displayId = displayId)
        session.startStream(streamId)
        if (session === controlSession) ownedStreams.started(streamId)
        return null
    }

    private fun stopMonitorByDisplay(session: ControlClient.ControlSession, displayId: String) {
        val attached = session.listStreams().firstOrNull { it.displayId == displayId && it.running && it.streamId in 2..MAX_STREAMS }
        if (attached != null) {
            session.stopStream(attached.streamId)
            if (session === controlSession) ownedStreams.stopped(attached.streamId)
        }
    }

    private fun isRecoverableControlError(error: Exception): Boolean {
        val message = error.message?.lowercase() ?: return false
        return message.contains("broken pipe") ||
            message.contains("connection reset") ||
            message.contains("socket closed") ||
            message.contains("eof") ||
            message.contains("unexpected end of stream")
    }

    private fun openTransientControlSession(config: StreamConfig): ControlClient.ControlSession {
        val pairingToken = resolvePairingToken(config)
        val transientClient = ControlClient(pairingToken = pairingToken, logger = logger)
        appendDebugLog(
            "debug",
            "Topology: opening transient session ${config.host}:${config.controlPort}",
            forwardToHost = false,
        )
        return transientClient.openSession(
            config.host,
            config.controlPort,
            config.streamPort,
        )
    }

    private fun appendDebugLog(
        level: String,
        message: String,
        session: ControlClient.ControlSession? = null,
        forwardToHost: Boolean = true,
    ) {
        val line = "[${level.uppercase()}] $message"
        mutableState.update { current ->
            val next = (current.debugLogs + line).takeLast(MAX_DEBUG_LOGS)
            current.copy(debugLogs = next)
        }
        if (FORWARD_CLIENT_LOGS_TO_HOST && forwardToHost && session != null) {
            emitClientLogToHost(session, level, message)
        }
    }

    private inline fun <T> topologyStep(
        name: String,
        session: ControlClient.ControlSession,
        block: () -> T,
    ): T {
        appendDebugLog("debug", "Topology step: $name", session)
        return try {
            val result = block()
            appendDebugLog("debug", "Topology step OK: $name", session)
            result
        } catch (e: Exception) {
            appendDebugLog("error", "Topology step FAILED: $name -> ${e.message ?: "unknown"}", session)
            throw e
        }
    }

    private fun emitClientLogToHost(
        session: ControlClient.ControlSession,
        level: String,
        message: String,
    ) {
        try {
            session.sendClientLog(level, message)
        } catch (e: Exception) {
            logger.warn(
                TAG,
                "Failed to forward client log to host",
                mapOf("error" to e.message, "level" to level, "message" to message),
            )
        }
    }

    private fun reconcileExtraReceivers(config: StreamConfig) {
        val status = mutableState.value.streamState.status
        if (status != StreamState.Status.Streaming && status != StreamState.Status.Connecting &&
            !(status == StreamState.Status.Error && ownedStreams.all().any { it != 1 })) {
            stopAllExtraReceivers()
            updateReceiverRunningState()
            return
        }

        val desiredIds = mutableState.value.monitorPanels
            .asSequence()
            .filter { it.running && it.streamId != 1 }
            .map { it.streamId }
            .toSet()

        val staleIds = extraReceivers.keys.filter { it !in desiredIds || extraRenderSurfaces[it] == null }
        staleIds.forEach { streamId ->
            extraReceivers.remove(streamId)?.stop()
        }

        desiredIds.forEach { streamId ->
            if (extraReceivers[streamId]?.isRunning() == true) return@forEach
            val surface = extraRenderSurfaces[streamId] ?: return@forEach
            if (controlSession == null && !openControlSession(config)) {
                return
            }
            if (!ensureStreamStarted(streamId)) {
                return@forEach
            }
            startExtraReceiver(streamId, config, surface)
        }

        updateReceiverRunningState()
    }

    private fun stopAllExtraReceivers() {
        extraReceivers.values.forEach { it.stop() }
        extraReceivers.clear()
    }

    private fun updateReceiverRunningState() {
        val running = streamReceiver.isRunning() || extraReceivers.values.any { it.isRunning() }
        mutableState.update { current -> current.copy(receiverRunning = running) }
    }

    private fun streamPortFor(streamId: Int, basePort: Int): Int {
        return basePort + (streamId - 1).coerceAtLeast(0)
    }

    private companion object {
        private const val TAG = "StreamSessionService"
        private const val HEARTBEAT_INTERVAL_MS = 5_000L
        private const val DEFAULT_PAIRING_TOKEN = "parallax"
        private const val MAX_STREAMS = 3
        private const val DEFAULT_MONITOR_WIDTH = 1920
        private const val DEFAULT_MONITOR_HEIGHT = 1080
        private const val MAX_DEBUG_LOGS = 200
        private const val FORWARD_CLIENT_LOGS_TO_HOST = true
    }

    private fun resolvePairingToken(config: StreamConfig): String {
        val accessPin = config.accessPin
        val pairingToken = config.pairingToken
        val shouldUseAccessPin = accessPin.contains('/') || (accessPin.isNotBlank() && (pairingToken.isBlank() || pairingToken == DEFAULT_PAIRING_TOKEN))
        val resolved = if (shouldUseAccessPin) accessPin else pairingToken
        logger.info(
            TAG,
            "Resolved pairing token",
            mapOf(
                "usingAccessPin" to shouldUseAccessPin,
                "pairingTokenBlank" to pairingToken.isBlank(),
                "accessPinBlank" to accessPin.isBlank(),
            ),
        )
        return resolved
    }
}
