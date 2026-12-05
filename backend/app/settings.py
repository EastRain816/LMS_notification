"""Read server secrets without printing them; .env changes apply on the next request."""
import os
from dataclasses import dataclass, field
from pathlib import Path

from dotenv import dotenv_values

ENV_PATH = Path(__file__).resolve().parents[1] / '.env'
DEFAULT_MODEL = 'gpt-6-luna'


@dataclass(frozen=True)
class Settings:
    api_key: str = field(repr=False)
    model: str = DEFAULT_MODEL
    timeout: float = 35
    cors_origins: tuple[str, ...] = ()


def load_settings() -> Settings:
    values = dotenv_values(ENV_PATH)
    def read(name: str, fallback: str = '') -> str:
        return os.getenv(name, values.get(name) or fallback).strip()
    try:
        timeout = min(35.0, max(1.0, float(read('MODEL_TIMEOUT_SECONDS', '35'))))
    except ValueError:
        timeout = 35
    return Settings(read('OPENAI_API_KEY'), read('OPENAI_MODEL', DEFAULT_MODEL) or DEFAULT_MODEL, timeout,
                    tuple(value.strip() for value in read('CORS_ORIGINS').split(',') if value.strip()))
