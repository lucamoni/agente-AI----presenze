import os
import google.generativeai as genai
import json
from typing import List, Dict
from models import Employee, Shift, Role
from datetime import datetime, timedelta
from dotenv import load_dotenv

load_dotenv()

class GeminiDataGenerator:
    def __init__(self, api_key: str = None):
        self.api_key = api_key or os.environ.get("GEMINI_API_KEY")
        if not self.api_key:
            print("WARNING: GEMINI_API_KEY not found. Data generation will use mock fallback.")
            self.use_mock = True
        else:
            genai.configure(api_key=self.api_key)
            # Use gemini-2.0-flash as it is available in the user's list
            self.model = genai.GenerativeModel('gemini-2.0-flash')
            self.use_mock = False

    def generate_employees(self, count: int = 5) -> List[Employee]:
        if self.use_mock:
            return self._mock_employees(count)

        prompt = f"""
        Generate a JSON list of {count} fictional retail employees.
        Each object should have:
        - name: string
        - roles: list of strings (allowed: "cashier", "stocker", "manager")
        - hourly_rate: float (between 12.0 and 25.0)
        - min_hours_per_week: int (0 to 20)
        - max_hours_per_week: int (20 to 40)
        - preferences: object mapping shift IDs (S1, S2, etc.) to a float 0.0-1.0 (preference score)
        
        Output ONLY valid JSON.
        """
        
        try:
            response = self.model.generate_content(prompt)
            # Cleanup JSON string
            text = response.text.replace("```json", "").replace("```", "")
            data = json.loads(text)
            
            employees = []
            used_names = set()
            
            for i, d in enumerate(data):
                roles = [Role(r) for r in d['roles'] if r in ["cashier", "stocker", "manager"]]
                if not roles: roles = [Role.CASHIER]
                
                name = d['name']
                original_name = name
                counter = 2
                while name in used_names:
                    name = f"{original_name} {counter}"
                    counter += 1
                used_names.add(name)
                
                employees.append(Employee(
                    id=f"E{i+1}", # Start ID from 1
                    name=name,
                    roles=roles,
                    hourly_rate=d['hourly_rate'],
                    min_hours_per_week=d['min_hours_per_week'],
                    max_hours_per_week=d['max_hours_per_week'],
                    preferences=d.get('preferences', {}) 
                ))
            return employees
        except Exception as e:
            print(f"Error generating employees with Gemini: {e}")
            print("Falling back to mock data due to API error (likely Rate Limit 429).")
            return self._mock_employees(count)

    def _mock_employees(self, count: int) -> List[Employee]:
        # Fallback if API fails
        import random
        employees = []
        
        first_names = ["Marco", "Giulia", "Alessandro", "Francesca", "Matteo", "Sofia", "Luca", "Alice", "Giovanni", "Martina", "Andrea", "Chiara", "Davide", "Sara", "Francesco", "Valentina", "Giuseppe", "Silvia", "Antonio", "Elena", "Federico", "Alessia", "Roberto", "Elisa", "Stefano", "Giorgia", "Riccardo", "Laura", "Simone", "Greta"]
        last_names = ["Rossi", "Bianchi", "Ferrari", "Esposito", "Ricci", "Rizzo", "Gallo", "Costa", "Fontana", "Conti", "Moretti", "Barbieri", "Marchetti", "Santoro", "Lombardi", "Giordano", "Russo", "Colombo", "Mancini", "Longo"]
        
        used_names = set()
        
        for i in range(count):
            # Generate unique realistic name
            name_base = f"{random.choice(first_names)} {random.choice(last_names)}"
            name = name_base
            counter = 2
            while name in used_names:
                name = f"{name_base} {counter}"
                counter += 1
            used_names.add(name)
            
            # Random preferences
            prefs = {
               f"S{k}": round(random.uniform(0.1, 1.0), 2) for k in range(1, 10)
            }
            
            roles_set = [Role.CASHIER]
            
            # Guarantee Role Coverage (Supply)
            if i == 0:
                roles_set = [Role.MANAGER, Role.CASHIER]
            elif i == 1:
                roles_set = [Role.STOCKER, Role.CASHIER]
            else:
                 r = random.random()
                 if r < 0.2: roles_set = [Role.MANAGER, Role.CASHIER]
                 elif r < 0.6: roles_set = [Role.STOCKER, Role.CASHIER]
            
            employees.append(Employee(
                id=f"E{i+1}",
                name=name,
                roles=roles_set,
                hourly_rate=round(random.uniform(12.0, 20.0), 2),
                max_hours_per_week=40,
                preferences=prefs
            ))
        return employees
