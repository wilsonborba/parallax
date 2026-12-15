package com.parallax.receiver.domain.model

data class UiState(
    val config: StreamConfig,
    val streamState: StreamState,
    val pairingToken: String,
    val controlPort: Int,
    val videoDimensions: VideoDimensions? = null,
    val monitorPanels: List<MonitorPanelState> = emptyList(),
    val monitorMode: MonitorMode = MonitorMode.Unknown,
    val availablePhysicalMonitors: Int = 0,
    val topologyBusy: Boolean = false,
    val topologyStatus: String? = null,
    val statsOverlayEnabled: Boolean = false,
    val receiverRunning: Boolean = false,
    val receiverStats: Map<Int, ReceiverStats> = emptyMap(),
    val debugLogs: List<String> = emptyList(),
)

enum class MonitorMode { Unknown, Virtual, Physical }
