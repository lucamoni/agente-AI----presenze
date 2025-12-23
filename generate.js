const fs = require('fs');

// CONFIGURAZIONE: 200 Record
const NUM_EMPLOYEES = 200;
const NUM_SHIFTS = 200;

// DATI DI BASE
const roles = ['Cashier', 'Manager', 'Stocker'];

// Liste Nomi/Cognomi estese per evitare duplicati su 200 record
const firstNames = [
    'Alessandro', 'Alessia', 'Alice', 'Andrea', 'Anna', 'Antonio', 'Aurora', 'Beatrice',
    'Camilla', 'Carlo', 'Chiara', 'Claudia', 'Claudio', 'Cristina', 'Daniele', 'Davide',
    'Diego', 'Edoardo', 'Elena', 'Eleonora', 'Elisa', 'Emanuele', 'Enrico', 'Fabio',
    'Federica', 'Federico', 'Filippo', 'Francesca', 'Francesco', 'Gaia', 'Giacomo', 'Giorgia',
    'Giovanni', 'Giulia', 'Giuseppe', 'Greta', 'Ilaria', 'Irene', 'Laura', 'Leonardo',
    'Lorenzo', 'Luca', 'Ludovica', 'Luigi', 'Manuela', 'Marco', 'Maria', 'Marta',
    'Martina', 'Matteo', 'Mattia', 'Michele', 'Michela', 'Monica', 'Nicola', 'Noemi',
    'Paola', 'Paolo', 'Pietro', 'Rebecca', 'Riccardo', 'Roberto', 'Salvatore', 'Sara',
    'Serena', 'Silvia', 'Simone', 'Simona', 'Sofia', 'Stefano', 'Tommaso', 'Valentina',
    'Valerio', 'Veronica', 'Vincenzo', 'Vittoria'
];

const lastNames = [
    'Rossi', 'Russo', 'Ferrari', 'Esposito', 'Bianchi', 'Romano', 'Colombo', 'Ricci',
    'Marino', 'Greco', 'Bruno', 'Gallo', 'Conti', 'De Luca', 'Mancini', 'Costa',
    'Giordano', 'Rizzo', 'Lombardi', 'Moretti', 'Barbieri', 'Fontana', 'Santoro', 'Mariani',
    'Rinaldi', 'Caruso', 'Ferrara', 'Galli', 'Martini', 'Leone', 'Longo', 'Gentile',
    'Martinelli', 'Vitale', 'Lombardo', 'Serra', 'Coppola', 'De Santis', 'D\'Angelo', 'Marchetti',
    'Parisi', 'Villa', 'Conte', 'Ferraro', 'Ferri', 'Fabbri', 'Bianco', 'Marini',
    'Grasso', 'Valentini', 'Messina', 'Sala', 'De Angelis', 'Gatti', 'Pellegrini', 'Palumbo',
    'Sanna', 'Farina', 'Rizzi', 'Monti', 'Cattaneo', 'Morelli', 'Amato', 'Silvestri',
    'Mazza', 'Testa', 'Grassi', 'Pellegrino', 'Carbone', 'Giuliani', 'Benedetti', 'Barone',
    'Rossetti', 'Caputo', 'Montanari', 'Guerra', 'Palmieri', 'Bernardi', 'Martino', 'Fiore'
];

// UTILS
const getRandom = (arr) => arr[Math.floor(Math.random() * arr.length)];
const getRandomInt = (min, max) => Math.floor(Math.random() * (max - min + 1)) + min;

// GENERAZIONE DIPENDENTI
const employees = [];
for (let i = 1; i <= NUM_EMPLOYEES; i++) {
    const role = getRandom(roles);
    const fname = getRandom(firstNames);
    const lname = getRandom(lastNames);

    // Logica stipendio specifica per i 3 ruoli
    let rate = 12.0; // Default
    if (role === 'Manager') rate = 22.0; // Più alto
    if (role === 'Cashier') rate = 13.5; // Medio
    if (role === 'Stocker') rate = 11.0; // Base

    employees.push({
        id: (1000 + i).toString(),
        fullName: `${fname} ${lname}`,
        primaryRole: role,
        contracts: {
            hoursPerWeek: getRandom([20, 24, 30, 40]),
            hourlyRate: rate
        }
    });
}

// GENERAZIONE TURNI
const shifts = [];
for (let i = 1; i <= NUM_SHIFTS; i++) {
    const dayOffset = getRandomInt(0, 14); // Turni spalmati su 2 settimane
    const hourStart = getRandomInt(6, 16);

    const date = new Date();
    date.setDate(date.getDate() + dayOffset);
    date.setHours(hourStart, 0, 0, 0);

    const duration = getRandom([4, 6, 8]);

    const startTime = date.getTime();
    const endTime = startTime + (duration * 60 * 60 * 1000);

    const startISO = new Date(startTime).toISOString().split('.')[0];
    const endISO = new Date(endTime).toISOString().split('.')[0];

    shifts.push({
        id: `s_${1000 + i}`,
        start: startISO,
        end: endISO,
        roleRequired: getRandom(roles) // Sarà sempre uno dei 3 ruoli
    });
}

const data = { employees, shifts };

// SALVATAGGIO
fs.writeFileSync('db.json', JSON.stringify(data, null, 2));
console.log(`✅ File db.json rigenerato (Solo ruoli: ${roles.join(', ')})`);
console.log(`   - ${employees.length} dipendenti`);
console.log(`   - ${shifts.length} turni`);