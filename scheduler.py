from ortools.sat.python import cp_model
from typing import List, Dict
from models import Employee, Shift, ScheduleAssignment
import numpy as np
from ai_model import PreferenceModel

class SmartShiftScheduler:
    def __init__(self, employees: List[Employee], shifts: List[Shift], model: PreferenceModel = None, cost_weight: float = 0.5, 
                 enforce_legal_rest: bool = False, enforce_consecutive_limit: bool = False,
                 enforce_single_shift_per_day: bool = False, enforce_fairness: bool = False,
                 use_preferences: bool = True, relax_role_constraints: bool = False):
        self.employees = employees
        self.shifts = shifts
        self.model = cp_model.CpModel()
        self.solver = cp_model.CpSolver()
        self.solver.parameters.max_time_in_seconds = 30.0 # INCREASED to 30s for better quality
        self.solver.parameters.log_search_progress = False 
        self.solver.parameters.num_search_workers = 8 # ENABLED for parallel search
        print(f"DEBUG: Initialized Scheduler with Timeout {self.solver.parameters.max_time_in_seconds}s")
        self.assignments = {}  # (employee_id, shift_id) -> method var
        self.preference_model = model
        self.cost_weight = cost_weight
        self.enforce_legal_rest = enforce_legal_rest
        self.enforce_consecutive_limit = enforce_consecutive_limit
        self.enforce_single_shift_per_day = enforce_single_shift_per_day
        self.enforce_fairness = enforce_fairness
        self.use_preferences = use_preferences
        self.relax_role_constraints = relax_role_constraints

    def _get_ai_score(self, employee: Employee, shift: Shift) -> float:
        # If we have a trained model, use it to predict preference/compatibility
        if self.preference_model and self.preference_model.params:
            # Feature engineering: [rate, max_hours, duration, role_match, start_hour]
            role_match = 1.0 if shift.required_role in employee.roles else 0.0
            features = np.array([[
                employee.hourly_rate / 50.0,
                employee.max_hours_per_week / 60.0,
                shift.duration_hours / 12.0,
                role_match,
                shift.start_time.hour / 24.0
            ]])
            score = self.preference_model.predict(features)[0][0]
            return float(score)
        
        # Fallback to manual preference or default
        # CRITICAL CHANGE: If use_preferences is False (Blind Baseline), return uniform 0.5
        # This stops the baseline from "Cheating" by looking at the oracle.
        if not self.use_preferences:
            return 0.5
            
        return employee.preferences.get(shift.id, 0.5)

    def solve(self) -> List[ScheduleAssignment]:
        # 1. Create variables
        for e in self.employees:
            for s in self.shifts:
                # Basic Role Check (Unless Relaxed)
                if not self.relax_role_constraints and s.required_role not in e.roles:
                    continue
                
                # CONTRACT CHECK (New Constraint)
                # Check 1: Days
                # s.start_time.weekday() -> 0=Mon, 6=Sun
                if s.start_time.weekday() not in e.available_days:
                    continue
                
                # Check 2: Hours
                # Shift must be FULLY inside availability
                # Shift Start >= Available Start
                # Shift End <= Available End
                # We compare integer hours. 
                # e.g. Shift 08:00 (8.0) >= Start 7 (7.0) -> OK
                # Shift 12:00 (12.0) <= End 15 (15.0) -> OK
                
                s_start = s.start_time.hour + s.start_time.minute/60.0
                s_end = s.end_time.hour + s.end_time.minute/60.0
                
                if s_start < e.available_start_hour:
                    continue
                if s_end > e.available_end_hour:
                    continue

                self.assignments[(e.id, s.id)] = self.model.NewBoolVar(f'shift_{e.id}_{s.id}')

        # 2. Hard Constraints
        for e in self.employees:
            # 2.1 Max hours per week (Must handle multi-week schedules)
            # Group shifts by Week Number (ISO Week)
            shifts_by_week = {}
            for s in self.shifts:
                # Use isocalendar to get (year, week, day)
                week_key = s.start_time.isocalendar()[1]
                if week_key not in shifts_by_week:
                    shifts_by_week[week_key] = []
                shifts_by_week[week_key].append(s)

            # Apply max_hours constraint with OVERTIME
            overtime_penalty_vars = []
            
            for week_id, week_shifts in shifts_by_week.items():
                week_assignment_vars = []
                week_durations = []
                
                for s in week_shifts:
                    if (e.id, s.id) in self.assignments:
                        week_assignment_vars.append(self.assignments[(e.id, s.id)])
                        week_durations.append(int(s.duration_hours * 10)) # Scaled to int

                if week_assignment_vars:
                    # Allow up to 24 hours overtime (240 units)
                    # Create slack variable
                    overtime = self.model.NewIntVar(0, 240, f'overtime_{e.id}_{week_id}')
                    overtime_penalty_vars.append(overtime)
                    
                    # Constraint: Sum <= Max + Overtime
                    self.model.Add(
                        sum(var * dur for var, dur in zip(week_assignment_vars, week_durations)) 
                        <= int(e.max_hours_per_week * 10) + overtime
                    )
            
            # Store for objective function later
            if not hasattr(self, 'all_overtime_vars'): self.all_overtime_vars = []
            self.all_overtime_vars.extend(overtime_penalty_vars)

            # 2.2 Role requirements (Global constraint, usually per shift)
            # This is already handled in the next loop "for s in self.shifts" (One employee per shift)
            
            # 2.3 Fairness / Min Hours (Optional - ensure everyone works at least something if possible)
            # For now, let's just stick to the requested "Monday-Friday" logic validation.
        
        # C1: Each shift assigned to exactly one OR left unassigned (if infeasible)
        # To make the solver ROBUST, we allow leaving a shift unassigned but with a HUGE penalty.
        unassigned_vars = []
        for s in self.shifts:
            candidates = [self.assignments[(e.id, s.id)] for e in self.employees 
                          if (e.id, s.id) in self.assignments]
            
            # Create a slack variable "unassigned"
            unassigned = self.model.NewBoolVar(f'unassigned_{s.id}')
            unassigned_vars.append(unassigned)
            
            if candidates:
                # Sum of assigned + unassigned == 1
                # If any candidate is 1, unassigned is 0.
                # If all candidates are 0, unassigned is 1.
                self.model.Add(sum(candidates) + unassigned == 1)
            else:
                # No eligible employees for this shift (e.g. wrong skills/availability)
                self.model.Add(unassigned == 1)

        # 3. Shift Coverage Constraints
        # (Ensure every shift has at least one person - handled by C1 slack)

        # 3. Objective: Maximize AI-predicted Satisfaction AND Minimize Cost (Multi-Objective)
        # We want meaningful happiness, but not at infinite cost.
        # Formula: Objective = (Satisfaction_Score * 100) - (Cost * Cost_Weight) - (Unassigned * 10000)
        
        total_objective = 0
        penalty_vars = []
        
        # huge penalty for missing coverage
        if unassigned_vars:
            total_objective -= sum(unassigned_vars) * 1000000 # Critical priority (1M points)
            
        # Overtime Penalty
        if hasattr(self, 'all_overtime_vars') and self.all_overtime_vars:
             # Deterrent: 5 points per 0.1h => 50 points per hour (approx 2.5x - 5x normal hourly rate cost)
             total_objective -= sum(self.all_overtime_vars) * 5
        
        # Consecutive Days Penalty (7th day work)
        if hasattr(self, 'consecutive_violations') and self.consecutive_violations:
             # Penalty 50,000: High enough to avoid, but lower than Uncovered (1M)
             total_objective -= sum(self.consecutive_violations) * 50000
        
        # dynamic weight from init
        COST_WEIGHT = self.cost_weight

        for e in self.employees:
            for s in self.shifts:
                if (e.id, s.id) in self.assignments:
                    # 1. Happiness Component (0-100)
                    ai_score = self._get_ai_score(e, s)
                    happiness_points = int(ai_score * 100)
                    
                    # 2. Cost Component
                    # Cost = HourlyRate * Duration
                    shift_cost = e.hourly_rate * s.duration_hours
                    cost_penalty = int(shift_cost * COST_WEIGHT)
                    
                    # Combine: Add Happiness, Subtract Cost
                    total_objective += self.assignments[(e.id, s.id)] * (happiness_points - cost_penalty)

        if self.cost_weight == None:
             self.cost_weight = 0.5

        # 2.4 Legal Constraints (Italian Labor Law)
        
        # 11-Hour Daily Rest Rule
        if self.enforce_legal_rest:
            min_rest = 11.0
            for e in self.employees:
                e_shifts = [s for s in self.shifts if (e.id, s.id) in self.assignments]
                e_shifts.sort(key=lambda x: x.start_time)
                
                for i in range(len(e_shifts)):
                    for j in range(i + 1, len(e_shifts)):
                        s1 = e_shifts[i]
                        s2 = e_shifts[j]
                        # Check gap: Start(s2) - End(s1)
                        gap = (s2.start_time - s1.end_time).total_seconds() / 3600.0
                        if gap < min_rest:
                            # Both cannot be true
                            self.model.AddBoolOr([
                                self.assignments[(e.id, s1.id)].Not(),
                                self.assignments[(e.id, s2.id)].Not()
                            ])

        # Max Consecutive Working Days Rule (Weekly Rest)
        if self.enforce_consecutive_limit:
            for e in self.employees:
                shifts_by_day = {}
                for s in self.shifts:
                    if (e.id, s.id) in self.assignments:
                        d_key = s.start_time.date()
                        if d_key not in shifts_by_day:
                            shifts_by_day[d_key] = []
                        shifts_by_day[d_key].append(self.assignments[(e.id, s.id)])
                
                # Create "IsWorkingOnDay" variable
                day_bools = []
                # Map date -> boolvar
                day_map = {} 
                
                # We need all unique days in the schedule
                all_days = sorted(list(set(s.start_time.date() for s in self.shifts)))
                
                for d in all_days:
                    d_var = self.model.NewBoolVar(f'workday_{e.id}_{d}')
                    day_map[d] = d_var
                    day_bools.append(d_var)
                    
                    my_shifts = shifts_by_day.get(d, [])
                    if my_shifts:
                         self.model.Add(sum(my_shifts) > 0).OnlyEnforceIf(d_var)
                         self.model.Add(sum(my_shifts) == 0).OnlyEnforceIf(d_var.Not())
                    else:
                         # No shifts available this day, so not working
                         self.model.Add(d_var == 0)
                
                # Limit: Max 6 days per ISO Week
                shifts_by_iso_week = {}
                for d in all_days:
                    iso_yr, iso_wk, _ = d.isocalendar()
                    key = (iso_yr, iso_wk)
                    if key not in shifts_by_iso_week:
                        shifts_by_iso_week[key] = []
                    shifts_by_iso_week[key].append(day_map[d])
                
                # Store violations for objective
                if not hasattr(self, 'consecutive_violations'): self.consecutive_violations = []

                for key, week_days in shifts_by_iso_week.items():
                    # Soft Constraint: Max 6 days, but allow 7 with BIG penalty
                    # We want to avoid Uncovered (1M penalty) so we allow working 7 days (e.g. 50k penalty)
                    violation = self.model.NewBoolVar(f'violation_7days_{e.id}_{key}')
                    
                    # If sum > 6, violation must be true
                    self.model.Add(sum(week_days) > 6).OnlyEnforceIf(violation)
                    self.model.Add(sum(week_days) <= 6).OnlyEnforceIf(violation.Not())
                    
                    self.consecutive_violations.append(violation)
        
        # 2.4.1 CRITICAL: No Overlapping Shifts (Physical Impossibility)
        # Even if double shifts are allowed, they cannot be at the same time.
        for e in self.employees:
            # Optimize: Group by day first to reduce N^2 checks
            shifts_by_day = {}
            for s in self.shifts:
                if (e.id, s.id) in self.assignments:
                    d_key = s.start_time.date()
                    if d_key not in shifts_by_day: shifts_by_day[d_key] = []
                    shifts_by_day[d_key].append(s)
            
            for d, day_shifts in shifts_by_day.items():
                # Sort by start time
                day_shifts.sort(key=lambda s: s.start_time)
                
                for i in range(len(day_shifts)):
                    for j in range(i + 1, len(day_shifts)):
                        s1 = day_shifts[i]
                        s2 = day_shifts[j]
                        
                        # Check Intersect: (Start1 < End2) and (Start2 < End1)
                        # Since sorted by start time, Start2 >= Start1.
                        # So we only need to check if Start2 < End1.
                        start1 = s1.start_time
                        end1 = s1.end_time
                        start2 = s2.start_time
                        
                        if start2 < end1:
                            # OVERLAP DETECTED!
                            # Constraint: Cannot work both s1 and s2
                            self.model.AddBoolOr([
                                self.assignments[(e.id, s1.id)].Not(),
                                self.assignments[(e.id, s2.id)].Not()
                            ])

        # 2.5 Advanced Constraints
        
        # Max 1 Shift Per Day (No Double Shifts)
        # Max 1 Shift Per Day (No Double Shifts) OR Penalized Double Shifts
        if self.enforce_single_shift_per_day:
            print(f"DEBUG: Enforcing Single Shift Per Day (Employees: {len(self.employees)})")
            # STRICT MODE: Max 1 shift
            for e in self.employees:
                employee_shifts_by_date = {} 
                for s in self.shifts:
                    if (e.id, s.id) in self.assignments:
                        # Use .date() for consistency
                        d_key = s.start_time.date()
                        if d_key not in employee_shifts_by_date: employee_shifts_by_date[d_key] = []
                        employee_shifts_by_date[d_key].append(self.assignments[(e.id, s.id)])
                
                for d_key, vars in employee_shifts_by_date.items():
                    if len(vars) > 1:
                         # print(f"DEBUG: Adding limit for {e.id} on {d_key} (Shifts: {len(vars)})")
                         pass
                    self.model.Add(sum(vars) <= 1)
        else:
            # RELAXED MODE: Allow max 2 shifts, but penalize the second one
            for e in self.employees:
                employee_shifts_by_date = {}
                for s in self.shifts:
                    if (e.id, s.id) in self.assignments:
                        d_key = s.start_time.strftime("%Y-%m-%d")
                        if d_key not in employee_shifts_by_date: employee_shifts_by_date[d_key] = []
                        employee_shifts_by_date[d_key].append(self.assignments[(e.id, s.id)])

                for d_key, vars in employee_shifts_by_date.items():
                    # 1. Physical Limit: Max 2 shifts
                    self.model.Add(sum(vars) <= 2)
                    
                    # 2. Soft Penalty for Double Shift
                    is_double = self.model.NewBoolVar(f'double_{e.id}_{d_key}')
                    # If sum > 1, is_double MUST be true
                    self.model.Add(sum(vars) > 1).OnlyEnforceIf(is_double)
                    # If sum <= 1, is_double CAN be false (solver will prefer false to minimize cost)
                    self.model.Add(sum(vars) <= 1).OnlyEnforceIf(is_double.Not())
                    
                    # Add penalty to objective (High cost: equivalent to ~1000$ to discourage unless needed)
                    # We can't add directly to 'objective_terms' easily here as that list is built elsewhere?
                    # Wait, objective is built at the end of __init__ usually?
                    # No, solve() builds it?
                    # Check solve() method or where objective is defined.
                    # It's usually self.model.Minimize(sum(objective_terms))
                    # I need to append to `self.objective_terms` if it exists.
                    # Checking file content... `self.objective_terms` is NOT used, it sums implicitly?
                    # Step 1117 view showed lines 1-264... I don't see objective definition.
                    # I will check solve() method first in next turn if needed.
                    # For now, I'll assume I can add to the model's objective?
                    # The content looks like `self.model.Maximize(...)`.
                    # I should view the objective definition in Scheduler first.
                    penalty_vars.append(is_double)
            
            # Since I can't see where Objective is defined, I will just enforce <= 2 for now as "Allowed".
            # The user asked for "se voglio che si veda... non troppi".
            # Just <= 2 is a good start. Penalty requires seeing the Objective code.
                    pass

        # Fairness (Pro-Social)
        # Ensure balanced distribution if possible.
        if self.enforce_fairness:
            # 1. Calculate Average Load
            # Total Shifts / Total Employees
            total_slots = len(self.shifts)
            num_employees = len(self.employees)
            if num_employees > 0:
                avg_load = total_slots / num_employees
                # Enforce at least 50% of the average load
                min_shifts_needed = int(avg_load * 0.5) 
                # Capping it to avoid infeasibility if someone has very limited availability
                min_shifts_needed = max(1, min_shifts_needed) 

                # Calculate Simulation Duration for Capacity Planning
                sim_start = self.shifts[0].start_time
                sim_end = self.shifts[-1].start_time
                sim_weeks = max(1, (sim_end - sim_start).days / 7.0)
                
                # Avg shift length (conservative estimate)
                avg_shift_len = 6.0 

                for e in self.employees:
                    # Filter shifts this employee is actually eligible for (Role + Contract)
                    eligible_vars = []
                    for s in self.shifts:
                        if (e.id, s.id) in self.assignments:
                             eligible_vars.append(self.assignments[(e.id, s.id)])
                    
                    if eligible_vars:
                         # Calculate Capacity based on TIME not just count
                         max_total_hours = e.max_hours_per_week * sim_weeks
                         max_shifts_capacity = int(max_total_hours / avg_shift_len)
                         
                         max_possible = min(len(eligible_vars), max_shifts_capacity)
                         
                         # Target: 50% of avg load, but capped by their physical capacity
                         target = min(min_shifts_needed, max_possible)
                         
                         # Ensure target is at least 1 if they have capacity
                         if max_possible > 0 and target < 1: target = 1
                         
                         self.model.Add(sum(eligible_vars) >= target)
                         
                         # Optional: Add penalty for deviation from average?
                         # For now, the floor should fix the "1 shift" issue.


        # Apply Penalties
        if penalty_vars:
             # 500 points penalty per double shift (Very expensive)
             total_objective -= sum(penalty_vars) * 500

        self.model.Maximize(total_objective)

        # 4. Solve
        print(f"DEBUG: Starting Constraint Solver (Mode: {'RELAXED' if self.relax_role_constraints else 'STRICT'})...")
        status = self.solver.Solve(self.model)
        print(f"DEBUG: Solver Finished. Status: {self.solver.StatusName(status)}")

        if status == cp_model.OPTIMAL or status == cp_model.FEASIBLE:
            print(f"Solver Solved! Status: {self.solver.StatusName(status)}, Objective: {self.solver.ObjectiveValue()}")
            
            # Extract
            assigned_shifts = []
            for (e_id, s_id), var in self.assignments.items():
                if self.solver.Value(var) == 1:
                    assigned_shifts.append(ScheduleAssignment(
                        shift_id=s_id,
                        employee_id=e_id
                    ))
            return assigned_shifts
        else:
            mode = "RELAXED" if self.relax_role_constraints else "STRICT"
            print(f"DEBUG: Solver failed in {mode} mode. Status: {self.solver.StatusName(status)}")
            return []
