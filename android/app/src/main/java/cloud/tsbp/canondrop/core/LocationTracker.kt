package cloud.tsbp.canondrop.core

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.Looper
import androidx.core.content.ContextCompat
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

data class LocationTrackerState(
    val hasPermission: Boolean = false,
    val isTracking: Boolean = false,
    val latitude: Double? = null,
    val longitude: Double? = null,
    val altitude: Double? = null,
    val accuracyMeters: Float? = null,
    val provider: String? = null,
    val updatedAtMs: Long = 0L
)

class LocationTracker(
    private val context: Context,
    private val onLog: (String) -> Unit
) {
    private val locationManager = context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
    private val _state = MutableStateFlow(LocationTrackerState())
    val state: StateFlow<LocationTrackerState> = _state.asStateFlow()

    @Volatile
    private var lastLocation: Location? = null
    @Volatile
    private var trackingActive = false

    private val listener = object : LocationListener {
        override fun onLocationChanged(location: Location) {
            acceptLocation(location)
        }

        @Deprecated("Deprecated in Java")
        override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit
        override fun onProviderEnabled(provider: String) = Unit
        override fun onProviderDisabled(provider: String) = Unit
    }

    fun hasLocationPermission(): Boolean {
        val fine = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        val coarse = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
        return fine || coarse
    }

    @SuppressLint("MissingPermission")
    fun startIfPermitted() {
        val granted = hasLocationPermission()
        _state.update { it.copy(hasPermission = granted) }
        val lm = locationManager
        if (!granted || lm == null) return

        // Seed immediately from best cached system location (Fused / GPS / Network / Passive)
        seedFromLastKnown()

        if (trackingActive) return
        val providers = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                add(LocationManager.FUSED_PROVIDER)
            }
            add(LocationManager.NETWORK_PROVIDER)
            add(LocationManager.GPS_PROVIDER)
            add(LocationManager.PASSIVE_PROVIDER)
        }

        var registeredAny = false
        for (p in providers) {
            runCatching {
                if (lm.allProviders.contains(p) && lm.isProviderEnabled(p)) {
                    lm.requestLocationUpdates(p, 5_000L, 3f, listener, Looper.getMainLooper())
                    registeredAny = true
                }
            }
        }
        trackingActive = registeredAny
        _state.update { it.copy(isTracking = registeredAny) }
        if (registeredAny) {
            onLog("GPS / Geotagging ativo no tablet")
        }
    }

    fun stop() {
        if (!trackingActive) return
        runCatching { locationManager?.removeUpdates(listener) }
        trackingActive = false
        _state.update { it.copy(isTracking = false) }
    }

    @SuppressLint("MissingPermission")
    fun latestLocation(): Location? {
        if (!hasLocationPermission()) return null
        if (lastLocation == null) {
            seedFromLastKnown()
        }
        return lastLocation
    }

    @SuppressLint("MissingPermission")
    private fun seedFromLastKnown() {
        val lm = locationManager ?: return
        val candidates = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                add(LocationManager.FUSED_PROVIDER)
            }
            add(LocationManager.GPS_PROVIDER)
            add(LocationManager.NETWORK_PROVIDER)
            add(LocationManager.PASSIVE_PROVIDER)
        }.mapNotNull { provider ->
            runCatching { lm.getLastKnownLocation(provider) }.getOrNull()
        }
        val best = candidates.maxWithOrNull(compareBy<Location> { it.time }.thenByDescending { it.accuracy })
        if (best != null) {
            acceptLocation(best)
        }
    }

    private fun acceptLocation(loc: Location) {
        val prev = lastLocation
        // Prefer newer fix, or much higher accuracy if timestamps are close
        if (prev != null && loc.time + 15_000L < prev.time) return
        lastLocation = loc
        _state.update {
            it.copy(
                hasPermission = true,
                latitude = loc.latitude,
                longitude = loc.longitude,
                altitude = if (loc.hasAltitude()) loc.altitude else null,
                accuracyMeters = if (loc.hasAccuracy()) loc.accuracy else null,
                provider = loc.provider,
                updatedAtMs = loc.time
            )
        }
    }
}
