from pydantic import BaseModel, Field
from typing import List, Optional
from datetime import datetime
from enum import Enum

class Role(str, Enum):
    CASHIER = "cashier"
    STOCKER = "stocker"
    MANAGER = "manager"
    # Add other roles as needed

class Shift(BaseModel):
    id: str
    start_time: datetime
    end_time: datetime
    required_role: Role
    duration_hours: float = 0.0 # Helpful for calculation

    @property
    def duration_hours(self) -> float:
        return (self.end_time - self.start_time).total_seconds() / 3600

class Employee(BaseModel):
    id: str
    name: str
    roles: List[Role]
    hourly_rate: float
    min_hours_per_week: float = 0
    max_hours_per_week: float = 40
    max_consecutive_days: int = 5
    # Preferences could be a dictionary of {shift_id: preference_score}
    # where score is 0-1 (0=hate, 1=love)
    # or simple availability
    preferences: dict[str, float] = {}

    # Contractual Constraints
    available_start_hour: int = 0  # 0-24
    available_end_hour: int = 24   # 0-24
    available_days: List[int] = Field(default_factory=lambda: [0,1,2,3,4,5,6]) # 0=Mon, 6=Sun

class Availability(BaseModel):
    employee_id: str
    start_time: datetime
    end_time: datetime
    is_available: bool = True

class ScheduleAssignment(BaseModel):
    shift_id: str
    employee_id: str
