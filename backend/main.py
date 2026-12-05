import math
import os
from datetime import datetime, timedelta, timezone
from typing import Literal, Optional

from dotenv import load_dotenv
from fastapi import FastAPI, HTTPException, Path, Query
from pydantic import BaseModel, Field
from sqlalchemy import create_engine, text
from sqlalchemy.orm import sessionmaker

load_dotenv()

from dotenv import load_dotenv

load_dotenv()

DATABASE_URL = os.getenv(
    "DATABASE_URL",
    None,
)

if not DATABASE_URL:
    raise RuntimeError('DATABASE_URL ortam degiskeni tanimli degil')

engine = create_engine(
    DATABASE_URL,
    pool_pre_ping=True,
    connect_args={"connect_timeout": 5},
)
SessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)

app = FastAPI(title="Engelsiz Adim API", version="0.3.0")

ObstacleType = Literal["broken_sidewalk", "illegal_parking", "missing_ramp", "road_work"]
VerificationOutcome = Literal["still_there", "cleared"]


class ObstacleCreate(BaseModel):
    obstacle_type: ObstacleType
    latitude: float = Field(..., ge=-90.0, le=90.0)
    longitude: float = Field(..., ge=-180.0, le=180.0)
    is_temporary: bool = False
    description: Optional[str] = Field(default=None, max_length=500)
    reporter_id: Optional[int] = Field(default=None, ge=1)


class VerificationCreate(BaseModel):
    outcome: VerificationOutcome
    user_id: Optional[int] = Field(default=None, ge=1)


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


@app.post("/obstacles/{obstacle_id}/verify", status_code=201)
def verify_obstacle(
    payload: VerificationCreate,
    obstacle_id: int = Path(..., ge=1),
):
    now = datetime.now(timezone.utc)
    delta = 0.25 if payload.outcome == "still_there" else -0.30

    select_sql = text(
        """
        SELECT id, trust_score, status
        FROM obstacles
        WHERE id = :obstacle_id
        """
    )
    insert_verify_sql = text(
        """
        INSERT INTO verifications (obstacle_id, user_id, outcome, created_at)
        VALUES (:obstacle_id, :user_id, :outcome, :now)
        RETURNING id, obstacle_id, user_id, outcome, created_at
        """
    )
    update_obstacle_sql = text(
        """
        UPDATE obstacles
        SET trust_score = :new_score,
            status = :new_status,
            last_verified_at = :now
        WHERE id = :obstacle_id
        RETURNING id, trust_score, status, last_verified_at
        """
    )

    try:
        with SessionLocal() as db:
            obstacle = db.execute(select_sql, {"obstacle_id": obstacle_id}).mappings().first()
            if obstacle is None:
                raise HTTPException(status_code=404, detail="Obstacle not found")

            current_score = float(obstacle["trust_score"])
            new_score = round(min(99.99, max(0.0, current_score + delta)), 2)

            if payload.outcome == "cleared" and new_score <= 0.20:
                new_status = "cleared"
            else:
                new_status = obstacle["status"]

            verification_row = (
                db.execute(
                    insert_verify_sql,
                    {
                        "obstacle_id": obstacle_id,
                        "user_id": payload.user_id,
                        "outcome": payload.outcome,
                        "now": now,
                    },
                )
                .mappings()
                .one()
            )
            updated_obstacle = (
                db.execute(
                    update_obstacle_sql,
                    {
                        "obstacle_id": obstacle_id,
                        "new_score": new_score,
                        "new_status": new_status,
                        "now": now,
                    },
                )
                .mappings()
                .one()
            )
            db.commit()

        return {
            "verification": dict(verification_row),
            "obstacle": dict(updated_obstacle),
        }
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Failed to verify obstacle: {exc}")