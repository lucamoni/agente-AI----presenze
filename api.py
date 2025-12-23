from fastapi import FastAPI, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel
from typing import List, Dict, Any, Optional
from datetime import datetime, timedelta
import jax.numpy as jnp

# Import existing modules
from models import Employee, Shift, Role
from data_generator import GeminiDataGenerator
from ai_model import PreferenceModel
from scheduler import SmartShiftScheduler
from dotenv import load_dotenv
import os
import requests
import uuid

load_dotenv()

app = FastAPI()

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],  # Allows all origins
    allow_credentials=True,
    allow_methods=["*"],  # Allows all methods
    allow_headers=["*"],  # Allows all headers
)

# Global state for demo purposes
# In a real app, this would be in a DB
state = {
    "employees": [],
    "shifts": [],
    "model": None,
    "run_history": []
}

class GenerateRequest(BaseModel):
    count: int = 5
    business_open_hour: int = 8
    business_close_hour: int = 20
    business_days: List[int] = [0, 1, 2, 3, 4] # Mon-Fri default
    staff_requirements: Optional[Dict[str, int]] = None # Role -> Count per day
    employee_mix: Optional[Dict[str, int]] = None # Role -> Total Headcount to generate
    days: int = 14 # Default 2 weeks for faster testing

class OptimizeRequest(BaseModel):
    use_ai: bool = True
    cost_weight: float = 0.5 # Default balanced
    enforce_legal_rest: bool = False
    enforce_consecutive_limit: bool = False
    enforce_single_shift_per_day: bool = True
    enforce_fairness: bool = False
    enforce_fairness: bool = False
    allow_double_shifts: bool = False

class ImportRequest(BaseModel):
    api_url: Optional[str] = None # If None, check env or error
    api_key: Optional[str] = None # Potential auth header

@app.get("/")
def read_root():
    return {"message": "Shift Optimization AI API is running"}

@app.post("/import-data")
async def import_data(req: ImportRequest):
    # 1. Determine Source
    target_url = (req.api_url or os.getenv("EXTERNAL_API_URL") or "").rstrip('/')
    
    data_employees = []
    data_shifts = []

    # MOCK MODE for Testing
    if target_url == "MOCK":
        # Simulate external API response
        print("DEBUG: Using MOCK External Data")
        data_employees = [
            {"id": "ext_1", "fullName": "Luigi Verdi", "role": "Manager", "wage": 20.0, "contractHours": 40},
            {"id": "ext_2", "fullName": "Anna Rossi", "role": "Cashier", "wage": 12.0, "contractHours": 30},
            {"id": "ext_3", "fullName": "Marco Bianchi", "role": "Stocker", "wage": 11.5, "contractHours": 35},
            {"id": "ext_4", "fullName": "Giulia Neri", "role": "Cashier", "wage": 12.0, "contractHours": 20},
             {"id": "ext_5", "fullName": "Francesco Viola", "role": "Stocker", "wage": 12.0, "contractHours": 40}
        ]
        # Simulate shifts for next 7 days
        base_date = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0)
        for i in range(7):
            d = base_date + timedelta(days=i)
            # Morning Shift
            data_shifts.append({
                "id": f"s_ext_{i}_m", "start": (d+timedelta(hours=8)).isoformat(), "end": (d+timedelta(hours=14)).isoformat(), "role": "Cashier"
            })
            data_shifts.append({
                 "id": f"s_ext_{i}_sm", "start": (d+timedelta(hours=8)).isoformat(), "end": (d+timedelta(hours=14)).isoformat(), "role": "Stocker"
            })
            # Afternoon
            data_shifts.append({
                "id": f"s_ext_{i}_a", "start": (d+timedelta(hours=14)).isoformat(), "end": (d+timedelta(hours=20)).isoformat(), "role": "Cashier"
            })
               
    elif target_url:
        try:
            # Real Fetch
            # Expecting GET /employees and GET /shifts
            r_emp = requests.get(f"{target_url}/employees")
            r_emp.raise_for_status()
            data_employees = r_emp.json()
            
            r_shift = requests.get(f"{target_url}/shifts")
            r_shift.raise_for_status()
            data_shifts = r_shift.json()
        except Exception as e:
            raise HTTPException(status_code=400, detail=f"External API Error: {str(e)}")
    else:
        raise HTTPException(status_code=400, detail="No API URL provided and EXTERNAL_API_URL not set.")

    # 2. Normalize / Map to Internal Schema
    normalized_employees = []
    for e in data_employees:
        # Check mapping fields (adapt as needed based on real schema)
        role_str = e.get("role") or e.get("primaryRole") or "Cashier"
        contracts = e.get("contracts") or {}
        
        # Map Role String to Enum
        mapped_role = Role.CASHIER
        if "Manager" in role_str: mapped_role = Role.MANAGER
        elif "Stock" in role_str: mapped_role = Role.STOCKER
        
        # Map Wage/Hours (Handle nested or flat)
        wage = float(e.get("wage") or e.get("hourlyRate") or contracts.get("hourlyRate") or 15.0)
        hours = int(e.get("contractHours") or e.get("hoursPerWeek") or contracts.get("hoursPerWeek") or 40)
        
        # Internal Employee Model: id, name, roles (list), hourly_rate, max_hours_per_week...
        new_emp = Employee(
            id=str(e.get("id") or uuid.uuid4()),
            name=e.get("name") or e.get("fullName") or "Unknown",
            roles=[mapped_role],
            hourly_rate=wage,
            max_hours_per_week=hours,
            # Default preferences (Wide open for imported pros)
            available_start_hour=0,
            available_end_hour=24,
            available_days=[0,1,2,3,4,5,6] # Assume flexible if not specified
        )
        normalized_employees.append(new_emp)

    normalized_shifts = []
    for s in data_shifts:
        # Internal Shift Model: id, start_time (iso), end_time (iso), required_role
        # Calculate duration
        st = datetime.fromisoformat(s.get("start"))
        et = datetime.fromisoformat(s.get("end"))
        dur = (et - st).total_seconds() / 3600.0
        
        # Map Role String (e.g. "Cashier" -> "cashier")
        role_str = s.get("role") or s.get("roleRequired") or "Cashier"
        mapped_role = Role.CASHIER
        if "Manager" in role_str: mapped_role = Role.MANAGER
        elif "Stock" in role_str: mapped_role = Role.STOCKER
        
        new_s = Shift(
            id=str(s.get("id") or uuid.uuid4()),
            start_time=s.get("start"),
            end_time=s.get("end"),
            required_role=mapped_role,
        )
        # Note: duration_hours is a property in model, but if pydantic model has regular field, we might need to set it.
        # Checking models.py line 17: duration_hours: float = 0.0
        new_s.duration_hours = dur 
        
        normalized_shifts.append(new_s)

    # 3. Update State
    state["employees"] = normalized_employees
    state["shifts"] = normalized_shifts
    
    # POST-PROCESSING: Populate Preferences (Randomized for demo)
    import random
    for e in state["employees"]:
        e.preferences = {} 
        fav_time = random.choice(["M", "A", "Mgr"])
        
        for s in normalized_shifts:
             # Random "Appointment" blocker (5%)
             if random.random() < 0.05:
                 e.preferences[s.id] = 0.0
                 continue

             # Base Score
             base = 0.6
             if fav_time in s.id or random.random() > 0.5: base = 0.95
             
             # Daily Mood (random factor)
             mood = random.uniform(0.9, 1.1)
             e.preferences[s.id] = round(base * mood * random.uniform(0.9, 1.1), 2)
             e.preferences[s.id] = max(0.0, min(1.0, e.preferences[s.id]))

    # Reset Optimization state
    state["model"] = None
    
    return {
        "status": "success",
        "employees": [e.dict() for e in normalized_employees],
        "shifts": [s.dict() for s in normalized_shifts]
    }

@app.post("/generate-data")
async def generate_data(req: GenerateRequest):
    try:
        gen = GeminiDataGenerator()
        
        # Auto-scale employees to ensure feasibility
        # If we need 5 shifts/day, having 5 employees is risky (transfers/days off).
        # We want at least 1.5x - 2x coverage buffer.
        reqs = req.staff_requirements or {"cashier": 2, "stocker": 2, "manager": 1}
        
        # 1. Determine "General Shift Changes" (Time Blocks)
        total_open_hours = req.business_close_hour - req.business_open_hour
        num_blocks = 2 if total_open_hours >= 10 else 1 # Default 2 shifts (Morning/Afternoon)
        block_duration = total_open_hours / num_blocks
        
        # 2. Scale Employees based on User Input (Supply)
        # The user explicitly sets the Total Employee Pool size via `req.count`.
        # We strictly respect this, even if it's insufficient for the demand (which leads to unassigned shifts).
        generate_count = req.count
        
        # Generate Employees
        employees = gen.generate_employees(count=generate_count) 
        
        # POST-PROCESSING: Assign Contracts
        for i, emp in enumerate(employees):
            # Relaxed availability to ensure feasibility
            emp.available_start_hour = req.business_open_hour
            emp.available_end_hour = req.business_close_hour
            emp.name = f"{emp.name}" 
            emp.available_days = req.business_days
            
        state["employees"] = employees

        # 3. Generate Shifts
        shifts = []
        current_date = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0)
        days_to_generate = req.days # Use requested duration 
        
        for i in range(days_to_generate):
            day_date = current_date + timedelta(days=i)
            wd = day_date.weekday()
            
            if wd not in req.business_days:
                continue
                
            # Loop 1: Time Blocks (Morning / Afternoon)
            for b in range(num_blocks):
                # Calculate time logic
                start_hour_float = req.business_open_hour + (b * block_duration)
                end_hour_float = req.business_open_hour + ((b + 1) * block_duration)
                
                # Convert to dt
                def float_to_dt(f_hour):
                        h = int(f_hour)
                        m = int((f_hour - h) * 60)
                        return day_date.replace(hour=h, minute=m, second=0, microsecond=0)
                
                s_dt = float_to_dt(start_hour_float)
                e_dt = float_to_dt(end_hour_float)
                
                # Loop 2: Roles & Headcounts
                for role_name, count in reqs.items():
                    # Loop 3: Individual Slots
                    for k in range(count):
                        role_enum = Role.CASHIER
                        if "stock" in role_name.lower(): role_enum = Role.STOCKER
                        elif "manag" in role_name.lower(): role_enum = Role.MANAGER
                        
                        shift = Shift(
                            id=f"W{i//7}_D{wd+1}_B{b+1}_{role_name}_{k+1}", # Unique ID
                            start_time=s_dt,
                            end_time=e_dt,
                            required_role=role_enum,
                            duration_hours=block_duration
                        )
                        shifts.append(shift)

        state["shifts"] = shifts
        
        # POST-PROCESSING: Populate Preferences
        import random
        for e in state["employees"]:
            e.preferences = {} 
            fav_time = random.choice(["M", "A", "Mgr"])
            
            # Random "Appointment" blocker
            # 5% chance per shift slot to be unavailable
            
            for s in shifts:
                 # Check for explicit unavailability (Dentist etc)
                 if random.random() < 0.05:
                     e.preferences[s.id] = 0.0
                     continue

                 # Base Score
                 base = 0.6
                 if fav_time in s.id: base = 0.95
                 
                 # Daily Mood (random factor)
                 mood = random.uniform(0.9, 1.1)
                 
                 e.preferences[s.id] = round(base * mood * random.uniform(0.9, 1.1), 2)
                 
            # Normalize
            for k, v in e.preferences.items():
                e.preferences[k] = max(0.0, min(1.0, v))

        return {"status": "success", "employees": employees, "shifts": shifts, "message": f"Generated {len(shifts)} shifts based on business hours {req.business_open_hour}-{req.business_close_hour}"}

    except Exception as e:
        print(f"Error: {e}")
        import traceback
        traceback.print_exc()
        raise HTTPException(status_code=500, detail=str(e))

from fastapi.concurrency import run_in_threadpool

def _train_logic(current_employees, current_shifts):
    # Mock training loop - Optimized for Speed/Demo
    model = PreferenceModel()
    
    # 1. Use the current visible data
    training_employees = list(current_employees)
    
    # 2. Augment with fewer synthetic employees (Speed up)
    # Was 50, reduce to 15 for faster demo response
    gen = GeminiDataGenerator()
    synthetic_employees = gen._mock_employees(15) 
    training_employees.extend(synthetic_employees)
    
    # Create dummy training data
    X = [] 
    Y = [] 
    
    # Pre-calculate role matches to save time handling strings in loop
    # actually logic is fast enough for 25 * 60 = 1500 items
    
    for e in training_employees:
        for s in current_shifts:
             # Features: [rate, max_hours, duration, role_match, start_hour]
            role_match = 1.0 if s.required_role in e.roles else 0.0
            feat = [
                e.hourly_rate / 50.0,
                e.max_hours_per_week / 60.0,
                s.duration_hours / 12.0,
                role_match,
                s.start_time.hour / 24.0
            ]
            X.append(feat)
            
            # Label Generation
            if not role_match:
                target_score = 0.0 
            else:
                pref = e.preferences.get(s.id, 0.5)
                target_score = float(pref)

            Y.append([target_score])

    X_train = jnp.array(X)
    Y_train = jnp.array(Y)
    
    # Train single model (No best-of-3 for speed)
    # 10 Epochs is sufficient for this demo and much faster
    best_loss = 0.0
    
    for _ in range(10):
         loss = model.train_step(X_train, Y_train)
         best_loss = loss
         
    return model, best_loss

@app.post("/train-model")
async def train_model():
    print(f"DEBUG: train_model called. State keys: {state.keys()}")
    if "employees" in state: print(f"DEBUG: Employee count: {len(state['employees'])}")
    if "shifts" in state: print(f"DEBUG: Shift count: {len(state['shifts'])}")

    if not state["employees"] or not state["shifts"]:
         raise HTTPException(status_code=400, detail="No data to train on. Generate data first.")
         
    try:
        # Offload heavy training to threadpool to keep API responsive
        model, loss = await run_in_threadpool(_train_logic, state["employees"], state["shifts"])
        
        state["model"] = model
        
        # --- AUTOMATIC BENCHMARKING ---
        # Immediately run the "Gold Standard" optimization (Auto-Balance)
        # to serve as a reference point for all future Custom comparisons.
        print("DEBUG: Starting Gold Standard Benchmark (in thread)...")
        
        def benchmark():
             # Re-instantiate locally to be safe in thread
             s = SmartShiftScheduler(state["employees"], state["shifts"], model, cost_weight=0.5)
             return s.solve()

        assignments = await run_in_threadpool(benchmark)
        print(f"DEBUG: Benchmark finished. Found {len(assignments)} assignments.")
        
        # Calculate Auto Stats
        auto_score = 0.0
        auto_cost = 0.0
        if assignments:
            results = [] 
            # Re-calculate score/cost exactly as in optimize endpoint
            # For brevity effectively doing the summation here
            for a in assignments:
                emp = next(e for e in state["employees"] if e.id == a.employee_id)
                shift = next(s for s in state["shifts"] if s.id == a.shift_id)
                
                # Get Score
                role_match = 1.0 if shift.required_role in emp.roles else 0.0
                # feat construction above
                feat = [
                    emp.hourly_rate / 50.0,
                    emp.max_hours_per_week / 60.0,
                    shift.duration_hours / 12.0,
                    role_match,
                    shift.start_time.hour / 24.0
                ]
                # import jax.numpy as jnp  <-- Removed redundancy
                pred = model.predict(jnp.array(feat))
                score = float(pred.item()) if hasattr(pred, 'item') else float(pred[0])
                
                # Cost
                cost = emp.hourly_rate * shift.duration_hours
                
                auto_score += score
                auto_cost += cost
                
        state["baseline_auto"] = {"score": auto_score, "cost": auto_cost}
        print(f"Gold Standard Set: Score={auto_score}, Cost={auto_cost}")

        return {"message": f"Model trained. Gold Standard Benchmark set.", "loss": loss}
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))

@app.post("/optimize")
async def optimize_shifts(req: OptimizeRequest):
    # Load shared state
    if not state["employees"] or not state["shifts"]:
        raise HTTPException(status_code=400, detail="No data. Generate data first.")
        
    try:
        model_to_use = state["model"] if req.use_ai else None

        # --- Helper to Format Results ---
        def format_assignment_list(assign_list, is_strict_run):
            out_results = []
            if not assign_list:
                return out_results
            
            for a in assign_list:
                emp = next(e for e in state["employees"] if e.id == a.employee_id)
                shift = next(s for s in state["shifts"] if s.id == a.shift_id)
                
                # Ground Truth Score (Actual Preference)
                real_score = emp.preferences.get(shift.id, 0.0)
                score = float(real_score)

                out_results.append({
                    "shift_id": shift.id,
                    "shift_role": shift.required_role,
                    "shift_date": shift.start_time.strftime("%Y-%m-%d"),
                    "start_datetime": shift.start_time.isoformat(),
                    "shift_time": f"{shift.start_time.strftime('%H:%M')} - {shift.end_time.strftime('%H:%M')}",
                    "employee_name": emp.name,
                    "employee_id": emp.id,
                    "ai_score": score
                })
            return out_results

        # Setup Scheduler Instances
        # print("--- API: Preparing Parallel Solvers ---")
        
        # Strict Instance
        scheduler_strict = SmartShiftScheduler(
            state["employees"], state["shifts"], model_to_use, 
            cost_weight=req.cost_weight,
            enforce_legal_rest=req.enforce_legal_rest,
            enforce_consecutive_limit=req.enforce_consecutive_limit,
            enforce_single_shift_per_day=not req.allow_double_shifts,
            enforce_fairness=req.enforce_fairness,
            use_preferences=req.use_ai,
            relax_role_constraints=False
        )
        
        # Relaxed Instance
        scheduler_relaxed = SmartShiftScheduler(
            state["employees"], state["shifts"], model_to_use, 
            cost_weight=req.cost_weight,
            enforce_legal_rest=req.enforce_legal_rest,
            enforce_consecutive_limit=req.enforce_consecutive_limit,
            enforce_single_shift_per_day=not req.allow_double_shifts,
            enforce_fairness=req.enforce_fairness,
            use_preferences=req.use_ai,
            relax_role_constraints=True
        )

        # Run Parallel using AsyncIO
        import asyncio
        # print("--- API: Executing Solvers in Parallel (Max Wait: 15s) ---")
        
        loop = asyncio.get_running_loop()
        
        future_strict = loop.run_in_executor(None, scheduler_strict.solve)
        future_relaxed = loop.run_in_executor(None, scheduler_relaxed.solve)
        
        assignments_strict, assignments_relaxed = await asyncio.gather(future_strict, future_relaxed)
        
        # print(f"--- API: Parallel Run Complete ---")
        
        # Format Results
        results_strict = format_assignment_list(assignments_strict, True)
        results_relaxed = format_assignment_list(assignments_relaxed, False)
            
        # Calculate key metrics (Based on STRICT run for history/default view)
        total_score = sum(r["ai_score"] for r in results_strict)
        total_cost = 0.0
        
        # Calculate Labor Cost
        for r in results_strict:
             emp = next(e for e in state["employees"] if e.id == r["employee_id"])
             shift = next(s for s in state["shifts"] if s.id == r["shift_id"])
             total_cost += emp.hourly_rate * shift.duration_hours

        # --- HISTORY & DELTAS ---
        delta_score = 0.0
        delta_cost = 0.0
        delta_score_auto = 0.0
        delta_cost_auto = 0.0
        
        if req.use_ai:
            if state["run_history"]:
                last_run = state["run_history"][-1]
                delta_score = total_score - last_run["score"]
                delta_cost = total_cost - last_run["cost"]
            
            if state.get("baseline_auto"):
                auto = state["baseline_auto"]
                delta_score_auto = total_score - auto["score"]
                delta_cost_auto = total_cost - auto["cost"]
            
            state["run_history"].append({
                "score": total_score,
                "cost": total_cost,
                "weight": req.cost_weight
            })

        return {
            "assignments": results_strict,        # Default strict schedule
            "relaxed_assignments": results_relaxed, # New relaxed schedule
            "metrics": {
                "total_score": total_score,
                "average_satisfaction": (total_score / len(results_strict) * 100) if results_strict else 0.0,
                "total_cost": total_cost,
                "assignment_count": len(results_strict),
                "delta_score": delta_score,
                "delta_cost": delta_cost,
                "delta_score_auto": delta_score_auto,
                "delta_cost_auto": delta_cost_auto
            }
        }
    except Exception as e:
        import traceback
        traceback.print_exc()
        raise HTTPException(status_code=500, detail=str(e))

if __name__ == "__main__":
    import uvicorn
    uvicorn.run(app, host="0.0.0.0", port=8000)
