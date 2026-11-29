"""Live external world intelligence pipeline: Nominatim + OSRM + Open-Meteo (free, zero API keys).

Dynamically enriches any extracted origin & destination with:
- Exact lat/lon & ISO country code (auto-detecting cross-border rentals!)
- Real road driving distance (round-trip km) & drive time via OSRM
- Live destination forecast (temperature, snowfall cm, rain mm, road risk) via Open-Meteo
"""

from __future__ import annotations

import json
import math
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Dict, Optional, Tuple

from .event_bus import event_bus

_CACHE_LOCK = threading.Lock()
_GEO_CACHE: Dict[str, Tuple[float, Dict[str, Any]]] = {}
_ROUTE_CACHE: Dict[str, Tuple[float, Dict[str, Any]]] = {}
_WEATHER_CACHE: Dict[str, Tuple[float, Dict[str, Any]]] = {}
_MAX_CACHE_ENTRIES = 256
_GEO_CACHE_TTL_S = 24 * 3600.0
_ROUTE_CACHE_TTL_S = 24 * 3600.0
_WEATHER_CACHE_TTL_S = 3600.0


def _cache_get(cache: Dict[str, Tuple[float, Dict[str, Any]]], key: str, ttl_s: float) -> Optional[Dict[str, Any]]:
    now = time.time()
    with _CACHE_LOCK:
        entry = cache.get(key)
        if not entry:
            return None
        ts, val = entry
        if (now - ts) >= ttl_s:
            cache.pop(key, None)
            return None
        return dict(val)


def _cache_set(cache: Dict[str, Tuple[float, Dict[str, Any]]], key: str, val: Dict[str, Any], ttl_s: float) -> None:
    now = time.time()
    with _CACHE_LOCK:
        cache[key] = (now, dict(val))
        if len(cache) > _MAX_CACHE_ENTRIES:
            expired = [k for k, (ts, _) in cache.items() if (now - ts) >= ttl_s]
            for k in expired:
                cache.pop(k, None)
            while len(cache) > _MAX_CACHE_ENTRIES:
                oldest_key = min(cache.items(), key=lambda kv: kv[1][0])[0]
                cache.pop(oldest_key, None)

# Clean fallback coordinates only if external network is blocked/offline
_FALLBACK_GEO: Dict[str, Dict[str, Any]] = {
    "munich airport": {"lat": 48.3537, "lon": 11.7750, "country_code": "DE", "country": "Germany", "display_name": "Munich Airport (MUC), Germany"},
    "munich central station": {"lat": 48.1402, "lon": 11.5583, "country_code": "DE", "country": "Germany", "display_name": "Munich Central Station, Germany"},
    "munich": {"lat": 48.1351, "lon": 11.5820, "country_code": "DE", "country": "Germany", "display_name": "Munich, Germany"},
    "frankfurt airport": {"lat": 50.0379, "lon": 8.5622, "country_code": "DE", "country": "Germany", "display_name": "Frankfurt Airport (FRA), Germany"},
    "frankfurt": {"lat": 50.1109, "lon": 8.6821, "country_code": "DE", "country": "Germany", "display_name": "Frankfurt am Main, Germany"},
    "berlin airport": {"lat": 52.3667, "lon": 13.5033, "country_code": "DE", "country": "Germany", "display_name": "Berlin Brandenburg Airport (BER), Germany"},
    "berlin brandenburg airport": {"lat": 52.3667, "lon": 13.5033, "country_code": "DE", "country": "Germany", "display_name": "Berlin Brandenburg Airport (BER), Germany"},
    "berlin hauptbahnhof": {"lat": 52.5251, "lon": 13.3694, "country_code": "DE", "country": "Germany", "display_name": "Berlin Hauptbahnhof, Berlin, Germany"},
    "berlin central station": {"lat": 52.5251, "lon": 13.3694, "country_code": "DE", "country": "Germany", "display_name": "Berlin Hauptbahnhof, Berlin, Germany"},
    "berlin central train station": {"lat": 52.5251, "lon": 13.3694, "country_code": "DE", "country": "Germany", "display_name": "Berlin Hauptbahnhof, Berlin, Germany"},
    "berlin mitte": {"lat": 52.5200, "lon": 13.4050, "country_code": "DE", "country": "Germany", "display_name": "Berlin Mitte, Berlin, Germany"},
    "berlin": {"lat": 52.5200, "lon": 13.4050, "country_code": "DE", "country": "Germany", "display_name": "Berlin, Germany"},
    "hamburg": {"lat": 53.5511, "lon": 9.9937, "country_code": "DE", "country": "Germany", "display_name": "Hamburg, Germany"},
    "stuttgart": {"lat": 48.7758, "lon": 9.1829, "country_code": "DE", "country": "Germany", "display_name": "Stuttgart, Germany"},
    "cologne": {"lat": 50.9375, "lon": 6.9603, "country_code": "DE", "country": "Germany", "display_name": "Cologne, Germany"},
    "düsseldorf": {"lat": 51.2277, "lon": 6.7735, "country_code": "DE", "country": "Germany", "display_name": "Düsseldorf, Germany"},
    "st. anton am arlberg": {"lat": 47.1296, "lon": 10.2682, "country_code": "AT", "country": "Austria", "display_name": "St. Anton am Arlberg, Tyrol, Austria"},
    "st. anton": {"lat": 47.1296, "lon": 10.2682, "country_code": "AT", "country": "Austria", "display_name": "St. Anton am Arlberg, Tyrol, Austria"},
    "bellagio": {"lat": 45.9875, "lon": 9.2618, "country_code": "IT", "country": "Italy", "display_name": "Bellagio, Lake Como, Italy"},
    "lake como": {"lat": 45.9875, "lon": 9.2618, "country_code": "IT", "country": "Italy", "display_name": "Lake Como, Lombardy, Italy"},
    "riva del garda": {"lat": 45.8867, "lon": 10.8458, "country_code": "IT", "country": "Italy", "display_name": "Riva del Garda, Lake Garda, Italy"},
    "lake garda": {"lat": 45.6500, "lon": 10.6500, "country_code": "IT", "country": "Italy", "display_name": "Lake Garda, Italy"},
    "gardasee": {"lat": 45.6500, "lon": 10.6500, "country_code": "IT", "country": "Italy", "display_name": "Lake Garda, Italy"},
    "ikea brunnthal": {"lat": 48.0347, "lon": 11.6531, "country_code": "DE", "country": "Germany", "display_name": "IKEA München-Brunnthal, Germany"},
    "zermatt": {"lat": 46.0207, "lon": 7.7491, "country_code": "CH", "country": "Switzerland", "display_name": "Zermatt, Valais, Switzerland"},
    "zurich": {"lat": 47.3769, "lon": 8.5417, "country_code": "CH", "country": "Switzerland", "display_name": "Zurich, Switzerland"},
    "geneva": {"lat": 46.2044, "lon": 6.1432, "country_code": "CH", "country": "Switzerland", "display_name": "Geneva, Switzerland"},
    "innsbruck": {"lat": 47.2692, "lon": 11.4041, "country_code": "AT", "country": "Austria", "display_name": "Innsbruck, Tyrol, Austria"},
    "salzburg": {"lat": 47.8095, "lon": 13.0550, "country_code": "AT", "country": "Austria", "display_name": "Salzburg, Austria"},
    "kitzbühel": {"lat": 47.4492, "lon": 12.3919, "country_code": "AT", "country": "Austria", "display_name": "Kitzbühel, Tyrol, Austria"},
    "kitzbuehel": {"lat": 47.4492, "lon": 12.3919, "country_code": "AT", "country": "Austria", "display_name": "Kitzbühel, Tyrol, Austria"},
    "vienna": {"lat": 48.2082, "lon": 16.3738, "country_code": "AT", "country": "Austria", "display_name": "Vienna, Austria"},
    "cortina": {"lat": 46.5405, "lon": 12.1357, "country_code": "IT", "country": "Italy", "display_name": "Cortina d'Ampezzo, Dolomites, Italy"},
    "milan": {"lat": 45.4642, "lon": 9.1900, "country_code": "IT", "country": "Italy", "display_name": "Milan, Lombardy, Italy"},
    "venice": {"lat": 45.4408, "lon": 12.3155, "country_code": "IT", "country": "Italy", "display_name": "Venice, Veneto, Italy"},
    "verona": {"lat": 45.4384, "lon": 10.9916, "country_code": "IT", "country": "Italy", "display_name": "Verona, Veneto, Italy"},
    "bolzano": {"lat": 46.4983, "lon": 11.3548, "country_code": "IT", "country": "Italy", "display_name": "Bolzano, South Tyrol, Italy"},
    "chamonix": {"lat": 45.9237, "lon": 6.8694, "country_code": "FR", "country": "France", "display_name": "Chamonix-Mont-Blanc, France"},
    "garmisch": {"lat": 47.4917, "lon": 11.0955, "country_code": "DE", "country": "Germany", "display_name": "Garmisch-Partenkirchen, Germany"},
}

_WMO_LABELS = {
    0: "Clear sky",
    1: "Mainly clear",
    2: "Partly cloudy",
    3: "Overcast",
    45: "Fog",
    48: "Freezing fog",
    51: "Light drizzle",
    53: "Moderate drizzle",
    55: "Dense drizzle",
    61: "Light rain",
    63: "Moderate rain",
    65: "Heavy rain",
    66: "Freezing rain",
    67: "Heavy freezing rain",
    71: "Light snowfall",
    73: "Moderate snowfall",
    75: "Heavy snowfall",
    77: "Snow grains",
    80: "Rain showers",
    81: "Moderate rain showers",
    82: "Violent rain showers",
    85: "Snow showers",
    86: "Heavy snow showers",
    95: "Thunderstorm",
}


def _http_get_json(url: str, timeout: int = 8) -> Any:
    req = urllib.request.Request(
        url,
        headers={"User-Agent": "SIXTSixthSense-HackaTUM2026/1.0 (hackathon demo)"},
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8", errors="replace"))


def geocode_place(query: str) -> Dict[str, Any]:
    key = query.strip().lower()
    cached = _cache_get(_GEO_CACHE, key, _GEO_CACHE_TTL_S)
    if cached:
        event_bus.emit(
            "world_api",
            {
                "provider": "OpenStreetMap Nominatim",
                "query": query,
                "status": "ok" if cached.get("source") == "live_nominatim" else "fallback",
                "cached": True,
                "latency_ms": 0,
                "result": {"lat": round(cached["lat"], 4), "lon": round(cached["lon"], 4), "country": cached["country"]},
            },
        )
        return cached

    started = time.time()
    parts = [p.strip() for p in query.split(",") if p.strip()]
    queries_to_try = [query]
    if len(parts) >= 3:
        compact_q = f"{parts[0]}, {parts[-1]}"
        if compact_q.lower() != key:
            queries_to_try.append(compact_q)

    try:
        for q_cand in queries_to_try:
            url = (
                "https://nominatim.openstreetmap.org/search?"
                + urllib.parse.urlencode({"q": q_cand, "format": "jsonv2", "addressdetails": 1, "limit": 1})
            )
            rows = _http_get_json(url, timeout=7)
            if rows:
                r = rows[0]
                addr = r.get("address") or {}
                res = {
                    "lat": float(r["lat"]),
                    "lon": float(r["lon"]),
                    "country_code": (addr.get("country_code") or "DE").upper(),
                    "country": addr.get("country") or "Germany",
                    "display_name": r.get("display_name", query),
                    "source": "live_nominatim",
                }
                _cache_set(_GEO_CACHE, key, res, _GEO_CACHE_TTL_S)
                event_bus.emit(
                    "world_api",
                    {
                        "provider": "OpenStreetMap Nominatim",
                        "query": q_cand,
                        "status": "ok",
                        "latency_ms": int((time.time() - started) * 1000),
                        "result": {"lat": round(res["lat"], 4), "lon": round(res["lon"], 4), "country": res["country"]},
                    },
                )
                return dict(res)
    except Exception as exc:
        event_bus.emit(
            "world_api",
            {"provider": "OpenStreetMap Nominatim", "query": query, "status": "fallback", "error": str(exc)},
        )

    if key:
        for fk, fv in _FALLBACK_GEO.items():
            if fk in key or key in fk:
                res = {**fv, "source": "fallback_geo"}
                _cache_set(_GEO_CACHE, key, res, _GEO_CACHE_TTL_S)
                return dict(res)

    return {"lat": 48.1351, "lon": 11.5820, "country_code": "DE", "country": "Germany", "display_name": query, "source": "fallback_geo"}


def compute_driving_route(origin: Dict[str, Any], dest: Dict[str, Any]) -> Dict[str, Any]:
    cache_key = f"{origin['lat']:.3f},{origin['lon']:.3f}->{dest['lat']:.3f},{dest['lon']:.3f}"
    cached = _cache_get(_ROUTE_CACHE, cache_key, _ROUTE_CACHE_TTL_S)
    if cached:
        event_bus.emit(
            "world_api",
            {
                "provider": "OSRM Road Router",
                "status": "ok" if cached.get("source") == "live_osrm" else "fallback",
                "cached": True,
                "latency_ms": 0,
                "result": dict(cached),
            },
        )
        return cached

    started = time.time()
    try:
        url = (
            f"https://router.project-osrm.org/route/v1/driving/"
            f"{origin['lon']},{origin['lat']};{dest['lon']},{dest['lat']}?overview=false"
        )
        data = _http_get_json(url, timeout=8)
        routes = data.get("routes") or []
        if routes:
            one_way_km = round(float(routes[0]["distance"]) / 1000.0, 1)
            one_way_min = int(round(float(routes[0]["duration"]) / 60.0))
            res = {
                "one_way_km": one_way_km,
                "roundtrip_km": int(round(one_way_km * 2.0 + 35)),  # +35km local driving buffer
                "one_way_minutes": one_way_min,
                "source": "live_osrm",
            }
            _cache_set(_ROUTE_CACHE, cache_key, res, _ROUTE_CACHE_TTL_S)
            event_bus.emit(
                "world_api",
                {
                    "provider": "OSRM Road Router",
                    "status": "ok",
                    "latency_ms": int((time.time() - started) * 1000),
                    "result": res,
                },
            )
            return dict(res)
    except Exception as exc:
        event_bus.emit("world_api", {"provider": "OSRM Road Router", "status": "fallback", "error": str(exc)})

    # Haversine * 1.32 road factor fallback
    one_way_km = round(_haversine_km(origin["lat"], origin["lon"], dest["lat"], dest["lon"]) * 1.32, 1)
    res = {
        "one_way_km": max(15.0, one_way_km),
        "roundtrip_km": max(55, int(round(one_way_km * 2.0 + 30))),
        "one_way_minutes": max(20, int(round(one_way_km / 1.25))),
        "source": "fallback_haversine",
    }
    _cache_set(_ROUTE_CACHE, cache_key, res, _ROUTE_CACHE_TTL_S)
    return dict(res)


def fetch_destination_weather(dest: Dict[str, Any], start_date: str, end_date: str) -> Dict[str, Any]:
    cache_key = f"{dest['lat']:.2f},{dest['lon']:.2f}:{start_date}:{end_date}"
    cached = _cache_get(_WEATHER_CACHE, cache_key, _WEATHER_CACHE_TTL_S)
    if cached:
        event_bus.emit(
            "world_api",
            {
                "provider": "Open-Meteo Live Weather",
                "status": "ok" if cached.get("source") == "live_open_meteo" else "fallback",
                "cached": True,
                "latency_ms": 0,
                "result": {
                    "condition": cached.get("condition"),
                    "min_c": cached.get("temp_min_c"),
                    "max_c": cached.get("temp_max_c"),
                    "snow_cm": cached.get("snowfall_cm", 0),
                    "risk": cached.get("road_risk_level"),
                },
            },
        )
        return cached

    started = time.time()
    try:
        url = (
            "https://api.open-meteo.com/v1/forecast?"
            + urllib.parse.urlencode(
                {
                    "latitude": f"{dest['lat']:.4f}",
                    "longitude": f"{dest['lon']:.4f}",
                    "daily": "weather_code,temperature_2m_max,temperature_2m_min,precipitation_sum,snowfall_sum,wind_speed_10m_max",
                    "timezone": "auto",
                    "forecast_days": 14,
                }
            )
        )
        data = _http_get_json(url, timeout=8)
        daily = data.get("daily") or {}
        times = daily.get("time") or []

        # Pick overlapping trip days, or fall back to next 3 days if trip is >14d out
        idxs = [i for i, d in enumerate(times) if start_date <= d <= end_date]
        if not idxs:
            idxs = list(range(min(3, len(times))))

        raw_mins = daily.get("temperature_2m_min") or []
        raw_maxs = daily.get("temperature_2m_max") or []
        raw_snow = daily.get("snowfall_sum") or []
        raw_precip = daily.get("precipitation_sum") or []
        raw_wind = daily.get("wind_speed_10m_max") or []
        raw_codes = daily.get("weather_code") or []

        t_mins = [float(raw_mins[i]) for i in idxs if i < len(raw_mins) and raw_mins[i] is not None]
        t_maxs = [float(raw_maxs[i]) for i in idxs if i < len(raw_maxs) and raw_maxs[i] is not None]
        snow_cm = sum(float(raw_snow[i]) for i in idxs if i < len(raw_snow) and raw_snow[i] is not None)
        precip_mm = sum(float(raw_precip[i]) for i in idxs if i < len(raw_precip) and raw_precip[i] is not None)
        max_wind = max((float(raw_wind[i]) for i in idxs if i < len(raw_wind) and raw_wind[i] is not None), default=0.0)
        codes = [int(raw_codes[i]) for i in idxs if i < len(raw_codes) and raw_codes[i] is not None]
        worst_code = max(codes) if codes else 0
        cond = _WMO_LABELS.get(worst_code, "Variable mountain/regional conditions")

        min_c = round(min(t_mins), 1) if t_mins else 2.0
        max_c = round(max(t_maxs), 1) if t_maxs else 8.0
        is_winter = snow_cm >= 0.5 or min_c <= 0.5 or worst_code in (48, 66, 67, 71, 73, 75, 77, 85, 86)

        if snow_cm >= 3.0 or min_c <= -3.0 or worst_code in (66, 67, 75, 86):
            risk = "high"
        elif is_winter or precip_mm >= 8.0 or max_wind >= 40.0:
            risk = "medium_high"
        else:
            risk = "medium"

        summary = (
            f"Live Open-Meteo: {cond} ({min_c}°C to {max_c}°C"
            + (f", {snow_cm:.1f} cm snowfall" if snow_cm > 0 else "")
            + (f", {precip_mm:.1f} mm precip" if precip_mm >= 1.0 and snow_cm == 0 else "")
            + f", wind {max_wind:.0f} km/h)"
        )
        res = {
            "condition": cond,
            "temp_min_c": min_c,
            "temp_max_c": max_c,
            "snowfall_cm": round(snow_cm, 1),
            "precip_mm": round(precip_mm, 1),
            "max_wind_kmh": round(max_wind, 0),
            "is_winter_conditions": is_winter,
            "road_risk_level": risk,
            "summary": summary,
            "source": "live_open_meteo",
        }
        _cache_set(_WEATHER_CACHE, cache_key, res, _WEATHER_CACHE_TTL_S)
        event_bus.emit(
            "world_api",
            {
                "provider": "Open-Meteo Live Weather",
                "status": "ok",
                "latency_ms": int((time.time() - started) * 1000),
                "result": {"condition": cond, "min_c": min_c, "max_c": max_c, "snow_cm": round(snow_cm, 1), "risk": risk},
            },
        )
        return dict(res)
    except Exception as exc:
        event_bus.emit("world_api", {"provider": "Open-Meteo Live Weather", "status": "fallback", "error": str(exc)})
        return {
            "condition": "Seasonal Alpine/Regional Weather",
            "temp_min_c": -1.0,
            "temp_max_c": 6.0,
            "snowfall_cm": 0.0,
            "precip_mm": 2.0,
            "max_wind_kmh": 18.0,
            "is_winter_conditions": dest.get("lat", 48) < 47.6,
            "road_risk_level": "medium_high",
            "summary": "Seasonal forecast (offline fallback): cool conditions, mountain/regional roads",
            "source": "fallback_weather",
        }


def enrich_trip_world_data(
    origin_query: str,
    destination_query: str,
    pickup_date: str,
    return_date: str,
    origin_geo_override: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """Full live world pipeline: Nominatim (origin + dest) -> OSRM (road km) -> Open-Meteo (live weather)."""
    if (
        isinstance(origin_geo_override, dict)
        and origin_geo_override.get("lat") is not None
        and origin_geo_override.get("lon") is not None
    ):
        origin_geo = dict(origin_geo_override)
    else:
        origin_geo = geocode_place(origin_query)
    dest_geo = geocode_place(destination_query)
    route = compute_driving_route(origin_geo, dest_geo)
    weather = fetch_destination_weather(dest_geo, pickup_date, return_date)

    cross_border = origin_geo["country_code"] != dest_geo["country_code"]
    return {
        "origin_geo": origin_geo,
        "dest_geo": dest_geo,
        "route": route,
        "weather": weather,
        "cross_border": cross_border,
        "cross_border_country": dest_geo["country"] if cross_border else None,
        "live_sources": [origin_geo["source"], route["source"], weather["source"]],
    }


def _haversine_km(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    r = 6371.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = math.radians(lat2 - lat1)
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(a))
