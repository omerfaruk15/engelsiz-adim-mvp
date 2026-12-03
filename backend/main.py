import math
import os
from datetime import datetime, timedelta, timezone
from typing import Literal, Optional

from dotenv import load_dotenv
from fastapi import FastAPI, HTTPException, Query
from pydantic import BaseModel, Field
from sqlalchemy import create_engine, text
from sqlalchemy.orm import sessionmaker

load_dotenv()

DATABASE_URL = os.getenv(
    "DATABASE_URL",
    "postgresql+psycopg://postgres:pgpass123@localhost:5432/accessibility_db",
)

engine = create_engine(DATABASE_URL, pool_pre_ping=True)
SessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)

app = FastAPI(title="Engelsiz Adim API", version="0.2.0")

ObstacleType = Literal["broken_sidewalk", "illegal_parking", "missing_ramp", "road_work"]


class ObstacleCreate(BaseModel):
    obstacle_type: ObstacleType
    latitude: float = Field(..., ge=-90.0, le=90.0)
    longitude: float = Field(..., ge=-180.0, le=180.0)
    is_temporary: bool = False
    description: Optional[str] = Field(default=None, max_length=500)
    reporter_id: Optional[int] = None


def haversine_meters(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    earth_radius_m = 6_371_000.0
    phi1 = math.radians(lat1)
    phi2 = math.radians(lat2)
    d_phi = math.radians(lat2 - lat1)
    d_lambda = math.radians(lon2 - lon1)

    a = (
        math.sin(d_phi / 2) ** 2
        + math.cos(phi1) * math.cos(phi2) * math.sin(d_lambda / 2) ** 2
    )
    c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a))
    return earth_radius_m * c


@app.get("/health")
def health_check():
    try:
        with SessionLocal() as db:
            db.execute(text("SELECT 1"))
        return {"status": "ok", "database": "connected"}
    except Exception as exc:
        raise HTTPException(status_code=503, detail=f"Database unavailable: {exc}")


@app.post("/obstacles", status_code=201)
def create_obstacle(payload: ObstacleCreate):
    now = datetime.now(timezone.utc)
    ttl = timedelta(hours=24) if payload.is_temporary else timedelta(days=30)
    expires_at = now + ttl

    insert_sql = text(
        """
        INSERT INTO obstacles (
            reporter_id,
            obstacle_type,
            is_temporary,
            description,
            latitude,
            longitude,
            trust_score,
            status,
            created_at,
            last_verified_at,
            expires_at
        )
        VALUES (
            :reporter_id,
            :obstacle_type,
            :is_temporary,
            :description,
            :latitude,
            :longitude,
            1.00,
            'active',
            :now,
            :now,
            :expires_at
        )
        RETURNING id, obstacle_type, is_temporary, description, latitude, longitude,
                  trust_score, status, created_at, expires_at
        """
    )

    try:
        with SessionLocal() as db:
            row = (
                db.execute(
                    insert_sql,
                    {
                        "reporter_id": payload.reporter_id,
                        "obstacle_type": payload.obstacle_type,
                        "is_temporary": payload.is_temporary,
                        "description": payload.description,
                        "latitude": payload.latitude,
                        "longitude": payload.longitude,
                        "now": now,
                        "expires_at": expires_at,
                    },
                )
                .mappings()
                .one()
            )
            db.commit()
        return dict(row)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Failed to create obstacle: {exc}")


@app.get("/obstacles/nearby")
def get_nearby_obstacles(
    lat: float = Query(..., ge=-90.0, le=90.0),
    lon: float = Query(..., ge=-180.0, le=180.0),
    radius_m: float = Query(default=100.0, gt=0.0, le=5000.0),
):
    lat_delta = radius_m / 111_000.0
    cos_lat = max(math.cos(math.radians(lat)), 0.01)
    lon_delta = radius_m / (111_000.0 * cos_lat)

    query_sql = text(
        """
        SELECT id, obstacle_type, is_temporary, description, latitude, longitude,
               trust_score, status, created_at, expires_at
        FROM obstacles
        WHERE status = 'active'
          AND expires_at > NOW()
          AND latitude BETWEEN :min_lat AND :max_lat
          AND longitude BETWEEN :min_lon AND :max_lon
        """
    )

    try:
        with SessionLocal() as db:
            rows = (
                db.execute(
                    query_sql,
                    {
                        "min_lat": lat - lat_delta,
                        "max_lat": lat + lat_delta,
                        "min_lon": lon - lon_delta,
                        "max_lon": lon + lon_delta,
                    },
                )
                .mappings()
                .all()
            )

        nearby = []
        for r in rows:
            dist = haversine_meters(lat, lon, r["latitude"], r["longitude"])
            if dist <= radius_m:
                item = dict(r)
                item["distance_m"] = round(dist, 2)
                nearby.append(item)

        nearby.sort(key=lambda item: item["distance_m"])
        return {"count": len(nearby), "radius_m": radius_m, "items": nearby}
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Failed to fetch nearby obstacles: {exc}")