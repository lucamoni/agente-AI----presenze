import os
import numpy as np
import jax.numpy as jnp
from datetime import datetime, timedelta
from models import Employee, Shift, Role
from data_generator import GeminiDataGenerator
from ai_model import PreferenceModel
from scheduler import SmartShiftScheduler

def feature_engineering(employees: list[Employee], shifts: list[Shift], assignments: list) -> tuple:
    # Helper to convert data to tensors for training
    # For demo: random "good" assignments have high score, "bad" have low
    # In real life, this comes from historical data
    X = []
    Y = []
    
    for e in employees:
        for s in shifts:
            # Features: [rate, max_hours, duration, role_match, start_hour]
            role_match = 1.0 if s.required_role in e.roles else 0.0
            feat = [
                e.hourly_rate,
                e.max_hours_per_week,
                s.duration_hours,
                role_match,
                s.start_time.hour
            ]
            X.append(feat)
            
            # Label: Mock "Satisfaction" 
            # Prefer cheaper employees for business, or specific prefs for employee
            # Let's say: Label = 1.0 if match is good, 0.0 otherwise
            # Logic: Match if role matches AND (rate < 18 OR pref > 0.8)
            pref = e.preferences.get(s.id, 0.5)
            label = 1.0 if role_match and (e.hourly_rate < 18 or pref > 0.8) else 0.0
            Y.append([label])
            
    return jnp.array(X), jnp.array(Y)

def main():
    print("--- 1. Data Generation (Gemini API) ---")
    gen = GeminiDataGenerator()
    employees = gen.generate_employees(count=5)
    print(f"Generated {len(employees)} employees.")
    
    # Create some mock shifts
    base_time = datetime.now().replace(hour=8, minute=0, second=0, microsecond=0)
    shifts = [
        Shift(id="S1", start_time=base_time, end_time=base_time + timedelta(hours=4), required_role=Role.CASHIER),
        Shift(id="S2", start_time=base_time + timedelta(hours=4), end_time=base_time + timedelta(hours=8), required_role=Role.CASHIER),
        Shift(id="S3", start_time=base_time, end_time=base_time + timedelta(hours=8), required_role=Role.MANAGER),
    ]

    print("\n--- 2. Model Training (JAX/Haiku) ---")
    # Prepare training data (Self-supervised / Mock history)
    X_train, Y_train = feature_engineering(employees, shifts, [])
    
    model = PreferenceModel()
    model.init_params(input_dim=5)
    
    print("Training model...")
    for epoch in range(50):
        loss = model.train_step(X_train, Y_train)
        if epoch % 10 == 0:
            print(f"Epoch {epoch}: Loss = {loss:.4f}")

    print("\n--- 3. Smart Scheduling (AI-Driven) ---")
    scheduler = SmartShiftScheduler(employees, shifts, model)
    assignments = scheduler.solve()

    if assignments:
        print("\nOptimal Schedule Found (Optimized for AI Preference Score):")
        for a in assignments:
            emp = next(e for e in employees if e.id == a.employee_id)
            shift = next(s for s in shifts if s.id == a.shift_id)
            # Get the score the AI gave this assignment
            score = scheduler._get_ai_score(emp, shift)
            print(f"- Shift {shift.id} -> {emp.name} (AI Score: {score:.3f})")
    else:
        print("No feasible solution found.")

if __name__ == "__main__":
    main()
