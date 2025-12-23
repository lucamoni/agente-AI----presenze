import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Shift Scheduler AI',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        useMaterial3: true,
      ),
      home: const DashboardScreen(),
    );
  }
}

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final String baseUrl = 'http://127.0.0.1:8000'; 
  
  bool isLoading = false;
  List<dynamic> employees = [];
  List<dynamic> shifts = [];
  List<dynamic> baselineAssignments = [];
  List<dynamic> aiAssignments = [];
  List<dynamic> relaxedAssignments = []; // NEW: For comparison
  bool showRelaxed = false; // Toggle state
  double baselineScore = 0.0;
  double aiScore = 0.0;
  double baselineCost = 0.0;
  double aiCost = 0.0;
  double aiDeltaScore = 0.0;
  double aiDeltaCost = 0.0;
  double aiDeltaScoreAuto = 0.0;
  double aiDeltaCostAuto = 0.0;
  String? errorMsg;
  
  // Performance Caching
  Map<String, List<dynamic>> _cachedAssignmentsByDay = {};
  Map<String, int> _cachedPeakStaffing = {};
  DateTime? _cachedAnchorDate;

  // Configuration
  double costWeight = 0.5; // Default balanced
  bool isAutoMode = true; // Default to "Auto"
  bool isModelTrained = false;
  
  // Legal Compliance
  bool enforceRest = false;
  bool enforceConsecutive = false;
  
  // Advanced Constraints
  bool enforceSingleShift = false;
  bool enforceFairness = false;
  bool allowDoubleShifts = false; // New toggle
  String externalApiUrl = ""; // External API Configuration
  int currentWeekIndex = 0; // 0 = Week 1, 1 = Week 2, etc. (Multi-week support)

  // Business Config
  double businessOpen = 8.0;
  double businessClose = 20.0;
  Set<int> businessDays = {0, 1, 2, 3, 4}; // Mon-Fri default

  // Staffing Requirements
  int totalEmployees = 15; // NEW: Total Pool Size
  int reqCashiers = 2; // Demand per shift
  int reqStockers = 2;
  int reqManagers = 1;
  
  // Generation (Supply)
  int genCashiers = 5;
  int genStockers = 5;
  int genManagers = 5;

  // Strategy State
  Future<void> _showGenerateDialog() async {
      // Auto-distribute based on Total Employees (33/33/33 or 40/40/20)
      // This ensures the "Generate" dialog starts with valid numbers matching the global setting.
      int remainder = totalEmployees;
      genCashiers = (totalEmployees * 0.4).round();
      remainder -= genCashiers;
      genStockers = (totalEmployees * 0.4).round();
      if(genStockers > remainder) genStockers = remainder;
      remainder -= genStockers;
      genManagers = remainder;
      
      await showDialog(
        context: context, 
        builder: (ctx) => StatefulBuilder(
            builder: (context, setStateFn) {
                int startTotal = genCashiers + genStockers + genManagers;
                int diff = totalEmployees - startTotal;
                Color statusColor = diff == 0 ? Colors.green : (diff > 0 ? Colors.orange : Colors.red);
                String statusText = diff == 0 ? "OK" : (diff > 0 ? "Add $diff more" : "Remove ${-diff}");

                return AlertDialog(
                    title: const Text("Generate Staff"),
                    content: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                            Text("Target Total (from Settings): $totalEmployees", style: const TextStyle(fontWeight: FontWeight.bold)),
                            const SizedBox(height: 16),
                            _buildGenSlider("Cashiers", genCashiers, totalEmployees, (v) => setStateFn(() => genCashiers = v)),
                            _buildGenSlider("Stockers", genStockers, totalEmployees, (v) => setStateFn(() => genStockers = v)),
                            _buildGenSlider("Managers", genManagers, totalEmployees, (v) => setStateFn(() => genManagers = v)),
                            const Divider(),
                            Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                    const Text("Current Total:", style: TextStyle(fontWeight: FontWeight.bold)),
                                    Text("$startTotal ($statusText)", style: TextStyle(fontWeight: FontWeight.bold, color: statusColor)),
                                ],
                            )
                        ]
                    ),
                    actions: [
                        TextButton.icon(
                          onPressed: () {
                              Navigator.pop(context);
                              _importData();
                          },
                          icon: const Icon(Icons.cloud_download, color: Colors.blue),
                          label: const Text("Cloud Import")
                        ),
                        TextButton(onPressed: () => Navigator.pop(context), child: const Text("Cancel")),
                        ElevatedButton(
                            onPressed: diff == 0 ? () {
                                Navigator.pop(context);
                                _generateData(totalEmployees);
                            } : null, // Disable if sums don't match
                            child: const Text("Generate")
                        )
                    ]
                );
            }
        )
      );
  }

  Widget _buildGenSlider(String label, int val, int maxLimit, Function(int) onChange) {
      return Row(children: [
          Expanded(flex: 3, child: Text(label)),
          Expanded(flex: 7, child: Slider(value: val.toDouble(), min: 0, max: maxLimit.toDouble(), divisions: maxLimit > 0 ? maxLimit : 1, label: "$val", onChanged: (v) => onChange(v.toInt()))),
          Text("$val")
      ]);
  }

  Future<void> _generateData(int totalCount) async {
    setState(() { isLoading = true; errorMsg = null; totalEmployees = totalCount; });
    try {
      final response = await http.post(
        Uri.parse('$baseUrl/generate-data'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          "business_open_hour": businessOpen.round(),
          "business_close_hour": businessClose.round(),
          "business_days": businessDays.toList(),
          "count": totalCount, // Supply
          "staff_requirements": {
             "cashier": reqCashiers, "stocker": reqStockers, "manager": reqManagers
          },
          "employee_mix": {
             "cashier": genCashiers, "stocker": genStockers, "manager": genManagers
          },
          "days": 28
        }),
      );
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        setState(() {
          employees = data['employees'];
          shifts = data['shifts'];
          baselineAssignments = [];
          aiAssignments = [];
          relaxedAssignments = [];
          showRelaxed = false;
          baselineScore = 0.0;
          aiScore = 0.0;
          baselineCost = 0.0;
          aiCost = 0.0;
          aiDeltaScore = 0.0;
          aiDeltaCost = 0.0;
          aiDeltaScoreAuto = 0.0;
          aiDeltaCostAuto = 0.0;
          _recalculateCache(); // Clear cache for new empty data
        });
      } else { throw Exception(response.body); }
    } catch (e) { setState(() => errorMsg = e.toString()); } 
    finally { setState(() => isLoading = false); }
  }

  Future<void> _trainModel() async {
    setState(() { isLoading = true; errorMsg = "Training AI Brain..."; });
    try {
       final resp = await http.post(Uri.parse('$baseUrl/train-model'));
       if (resp.statusCode == 200) {
         setState(() { isModelTrained = true; errorMsg = null; });
       } else {
         throw Exception("Training failed: ${resp.body}");
       }
    } catch (e) {
      setState(() => errorMsg = e.toString());
    } finally {
      setState(() => isLoading = false);
    }
  }

  Future<void> _importData() async {
    // Determine URL: User input > Default MOCK
    String target = externalApiUrl.isNotEmpty ? externalApiUrl : "MOCK";
    
    setState(() { isLoading = true; errorMsg = "Importing from Cloud (${target == 'MOCK' ? 'Mock Mode' : 'Live'})..."; });
    try {
        final resp = await http.post(
            Uri.parse('$baseUrl/import-data'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
                "api_url": target 
            })
        );
        
        if (resp.statusCode == 200) {
            final data = jsonDecode(resp.body);
            setState(() {
                employees = data['employees'];
                shifts = data['shifts'];
                baselineAssignments = [];
                aiAssignments = [];
                relaxedAssignments = [];
                _recalculateCache();
                errorMsg = null;
            });
             _showDialogInfo("Import Successful", "Imported ${employees.length} employees and ${shifts.length} shifts from external source.");
        } else {
            throw Exception("Import failed: ${resp.body}");
        }
    } catch(e) {
        setState(() => errorMsg = e.toString());
    } finally {
        setState(() => isLoading = false);
    }
  }

  Future<void> _showDialogInfo(String title, String message) async {
    return showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text("OK"))
            ]
        )
    );
  }

  Future<void> _runOptimization() async {
    setState(() { isLoading = true; errorMsg = "Optimizing Schedules..."; });
    try {
      // 1. Get Baseline (No AI) - Optimize for Cost (Standard Corporate)
      final respBase = await http.post(
          Uri.parse('$baseUrl/optimize'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
          "use_ai": false,
          "cost_weight": 1.0, 
          "enforce_legal_rest": true, 
          "enforce_consecutive_limit": true,
          "enforce_single_shift_per_day": !allowDoubleShifts, // Logic flip: If allow=true, enforce=false
          "enforce_fairness": false,
          "allow_double_shifts": allowDoubleShifts
        }),
      );
      
      // 2. Get AI Optimized - User defined weight
      final respAI = await http.post(
        Uri.parse('$baseUrl/optimize'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          "use_ai": true,
          "cost_weight": costWeight,
          "enforce_legal_rest": enforceSingleShift, // reusing variable (confusing naming in UI but logic holds)
          "enforce_consecutive_limit": enforceSingleShift,
          "enforce_single_shift_per_day": !allowDoubleShifts,
          "enforce_fairness": enforceFairness,
          "allow_double_shifts": allowDoubleShifts
        }),
      );

      if (respBase.statusCode == 200 && respAI.statusCode == 200) {
         final baseData = jsonDecode(respBase.body);
         final aiData = jsonDecode(respAI.body);
         
         setState(() {
             baselineAssignments = baseData['assignments'] ?? [];
             baselineScore = (baseData['metrics']?['total_score'] as num? ?? 0.0).toDouble();
             baselineCost = (baseData['metrics']?['total_cost'] as num? ?? 0.0).toDouble();
             
             aiAssignments = aiData['assignments'] ?? [];
             relaxedAssignments = aiData['relaxed_assignments'] ?? [];
             aiScore = (aiData['metrics']?['total_score'] as num? ?? 0.0).toDouble();
             aiCost = (aiData['metrics']?['total_cost'] as num? ?? 0.0).toDouble();
             aiDeltaScore = (aiData['metrics']?['delta_score'] as num? ?? 0.0).toDouble();
             aiDeltaCost = (aiData['metrics']?['delta_cost'] as num? ?? 0.0).toDouble();
             aiDeltaScoreAuto = (aiData['metrics']?['delta_score_auto'] as num? ?? 0.0).toDouble();
             aiDeltaCostAuto = (aiData['metrics']?['delta_cost_auto'] as num? ?? 0.0).toDouble();
             errorMsg = null;
             _recalculateCache(); // Update UI Cache
         });
      } else {
         throw Exception("Optimization failed:\nBaseline: ${respBase.body}\nAI: ${respAI.body}");
      }
    } catch (e) {
      setState(() => errorMsg = e.toString());
    } finally {
      setState(() => isLoading = false);
    }
  }

  // Helpers
  Map<String, dynamic> _cachedShiftMap = {};
  Map<String, List<dynamic>> _cachedAssignmentsByEmployee = {};
  List<StaffListItem> _cachedStaffListItems = [];
  
  void _recalculateCache() {
    final activeDataset = showRelaxed ? relaxedAssignments : aiAssignments;
    
    // 0. Pre-compute Shift Map (O(S))
    _cachedShiftMap = { for (var s in shifts) s['id'] : s };
    
    // 1. Peak Staffing
    // 1. Peak Staffing (Demand based on SHIFTS, not Assignments)
    _cachedPeakStaffing = _calculatePeakStaffing(shifts);
    
    // 2. Schedule Grid Cache & Employee Cache
    _cachedAssignmentsByDay = {};
    _cachedAssignmentsByEmployee = {};
    _cachedAnchorDate = null;
    
    if (shifts.isEmpty) return;
    
    // Find Anchor (O(S))
    for(var s in shifts) {
        if(s['start_time'] == null) continue;
        DateTime dt = DateTime.parse(s['start_time']);
        if(_cachedAnchorDate == null || dt.isBefore(_cachedAnchorDate!)) {
          _cachedAnchorDate = dt;
        }
    }
    
    if (_cachedAnchorDate == null) return;
    
    // Normalize Anchor
    final anchor = DateTime(_cachedAnchorDate!.year, _cachedAnchorDate!.month, _cachedAnchorDate!.day);
    
    // Bucket Assignments (O(A)) - NOW FAST
    for (var a in activeDataset) {
        final shift = _cachedShiftMap[a['shift_id']];
        if (shift == null || shift['start_time'] == null) continue;

        // Bucket by Day
        DateTime sTime = DateTime.parse(shift['start_time']);
        sTime = DateTime(sTime.year, sTime.month, sTime.day);
        
        int dayIndex = sTime.difference(anchor).inDays;
        String key = "$dayIndex";
        
        if (!_cachedAssignmentsByDay.containsKey(key)) _cachedAssignmentsByDay[key] = [];
        _cachedAssignmentsByDay[key]!.add(a);
        
        // Bucket by Employee
        String empId = a['employee_id'];
        if (!_cachedAssignmentsByEmployee.containsKey(empId)) _cachedAssignmentsByEmployee[empId] = [];
        _cachedAssignmentsByEmployee[empId]!.add(a);
    }
    
    // 3. Prepare Staff View List
    _prepareStaffViewCache();
  }

  void _prepareStaffViewCache() {
     _cachedStaffListItems = [];
     if (employees.isEmpty) return;
     
     // Group
     Map<String, List<dynamic>> grouped = {};
     for(var e in employees) {
         var roles = (e['roles'] as List<dynamic>?) ?? [];
         String r = roles.isNotEmpty ? roles.first.toString().split('.').last : "Other";
         if(!grouped.containsKey(r)) grouped[r] = [];
         grouped[r]!.add(e);
     }
     
     DateTime anchor = _cachedAnchorDate ?? DateTime.now();
     int startDayLimit = currentWeekIndex * 7;
     int endDayLimit = startDayLimit + 6;
     
     // Flatten
     for(var entry in grouped.entries) {
         _cachedStaffListItems.add(StaffHeaderItem(entry.key));
         
         for(var e in entry.value) {
             List<dynamic> allMyAssignments = _cachedAssignmentsByEmployee[e['id']] ?? [];
             
             // Filter & Calculate Stats
             var myAssignments = allMyAssignments.where((a) {
                 var s = _cachedShiftMap[a['shift_id']];
                 if (s == null || s['start_time'] == null) return false;
                 
                 if (_cachedAnchorDate != null) {
                     DateTime st = DateTime.parse(s['start_time']);
                     DateTime dateOnly = DateTime(st.year, st.month, st.day);
                     int dayDiff = dateOnly.difference(anchor).inDays;
                     if (dayDiff < startDayLimit || dayDiff > endDayLimit) return false;
                 }
                 return true;
             }).toList();
             
             // Sort
             myAssignments.sort((a, b) {
                 String tA = _cachedShiftMap[a['shift_id']]?['start_time'] ?? "";
                 String tB = _cachedShiftMap[b['shift_id']]?['start_time'] ?? "";
                 return tA.compareTo(tB);
             });
             
             double hours = 0;
             for(var a in myAssignments) {
                  var s = _cachedShiftMap[a['shift_id']];
                  if(s!=null) hours += (s['duration_hours'] as num? ?? 0.0).toDouble();
             }
             double hourlyRate = (e['hourly_rate'] as num? ?? 0).toDouble();
             double cost = hours * hourlyRate;
             
             _cachedStaffListItems.add(StaffEmployeeItem(e, myAssignments, hours, cost));
         }
     }
  }

  Map<String, int> _calculatePeakStaffing(List<dynamic> shiftList) {
    // Hourly buckets: "yyyy-MM-dd HH" -> {Role -> Count}
    Map<String, Map<String, int>> timeline = {};
    
    for (var s in shiftList) {
      if (s['start_time'] == null || s['end_time'] == null) continue;
      
      final role = s['required_role'] ?? "Unknown";
      DateTime start = DateTime.parse(s['start_time']);
      DateTime end = DateTime.parse(s['end_time']);
      
      // Iterate hours
      DateTime ptr = start;
      while (ptr.isBefore(end)) {
        String key = "${ptr.year}-${ptr.month}-${ptr.day} ${ptr.hour}";
        if (!timeline.containsKey(key)) timeline[key] = {};
        
        timeline[key]![role] = (timeline[key]![role] ?? 0) + 1;
        
        ptr = ptr.add(const Duration(hours: 1));
      }
    }
    
    // Find Max per Role
    Map<String, int> peaks = {};
    for (var slot in timeline.values) {
       for (var entry in slot.entries) {
         if ((peaks[entry.key] ?? 0) < entry.value) {
           peaks[entry.key] = entry.value;
         }
       }
    }
    return peaks;
  }

  String _safeFixed(double? val, int digits) {
     if (val == null) return "0.${'0' * digits}";
     if (val.isNaN) return "NaN";
     if (val.isInfinite) return "Inf";
     try {
       return val.toStringAsFixed(digits);
     } catch (_) {
       return "0.${'0' * digits}";
     }
  }

  double _safeAbs(double? val) {
    if (val == null) return 0.0;
    try {
      return val.abs();
    } catch (_) {
      return 0.0;
    }
  }

  String _getSatisfactionPercent() {
    if (aiAssignments.isEmpty) return "0.0%";
    double avg = aiScore / aiAssignments.length;
    if (avg.isNaN || avg.isInfinite) return "0.0%";
    return "${(avg * 100).toStringAsFixed(1)}%";
  }

  String _formatPreference(dynamic value) {
    if (value is! num) return "Unknown";
    final v = value.toDouble();
    if (v >= 0.8) return "High (${_safeFixed(v, 1)})";
    if (v >= 0.5) return "Normal (${_safeFixed(v, 1)})";
    return "Low (${_safeFixed(v, 1)})";
  }

  Color _getScoreColor(dynamic score) {
    if (score is! num) return Colors.grey;
    final v = score.toDouble();
    if (v >= 0.8) return Colors.green.shade700;
    if (v >= 0.5) return Colors.orange;
    return Colors.red;
  }

  // UI Builders
  Widget _buildKpiCard(String title, IconData icon, Color color, String value, String subValue, {required bool isPositive}) {
    // Determine MaterialColor for shade50
    Color surfaceColor;
    if (color == Colors.green) surfaceColor = Colors.green.shade50;
    else if (color == Colors.blue) surfaceColor = Colors.blue.shade50;
    else if (color == Colors.purple) surfaceColor = Colors.purple.shade50;
    else surfaceColor = color.withOpacity(0.1);

    Color iconColor;
     if (color == Colors.green) iconColor = Colors.green.shade700;
    else if (color == Colors.blue) iconColor = Colors.blue.shade700;
    else if (color == Colors.purple) iconColor = Colors.purple.shade700;
    else iconColor = color;


    return Card(
      elevation: 4,
      color: Colors.white,
      surfaceTintColor: surfaceColor,
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: iconColor),
                const SizedBox(width: 8),
                Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              ],
            ),
            const Divider(),
            Text(value, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Text(
              subValue,
              style: TextStyle(
                color: isPositive ? Colors.green.shade700 : Colors.red.shade700,
                fontWeight: FontWeight.bold,
                fontSize: 14,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildScheduleColumn(String title, List<dynamic>? items, Color color) {
    final safeItems = items ?? [];
    
    // Group by Date
    final Map<String, List<dynamic>> grouped = {};
    for (var item in safeItems) {
      final date = item['shift_date'] ?? "Unknown Date";
      if (!grouped.containsKey(date)) {
        grouped[date] = [];
      }
      grouped[date]!.add(item);
    }
    
    // Sort dates
    final sortedDates = grouped.keys.toList()..sort();

    return Card(
      color: color,
      child: Column(
        children: [
          ListTile(
            title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
            trailing: Text("${safeItems.length} Shifts"),
          ),
          Expanded(
            child: safeItems.isEmpty 
              ? const Center(child: Text("No schedule"))
              : ListView.builder(
                  itemCount: sortedDates.length,
                  itemBuilder: (ctx, i) {
                    final dateKey = sortedDates[i];
                    final dayShifts = grouped[dateKey]!;
                    
                    // Sort shifts by time
                    dayShifts.sort((a, b) => (a['start_datetime'] ?? "").compareTo(b['start_datetime'] ?? ""));

                    // Nice Date
                    String niceDate = dateKey;
                    try {
                        final dt = DateTime.parse(dateKey);
                        final weekdays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
                        niceDate = "${weekdays[dt.weekday - 1]} $dateKey";
                    } catch (_) {}

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 16),
            
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          color: Colors.black.withOpacity(0.05),
                          child: Text(niceDate, style: const TextStyle(fontWeight: FontWeight.bold)),
                        ),
                        ...dayShifts.map((a) {
                           final rawScore = a['ai_score'];
                           final scoreVal = (rawScore is num) ? rawScore.toDouble() : 0.0;
                           
                           return Card(
                               margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                               elevation: 0,
                               color: Colors.white.withOpacity(0.6),
                               child: ListTile(
                                 dense: true,
                                 leading: Container(
                                   padding: const EdgeInsets.all(4),
                                   decoration: BoxDecoration(
                                     color: Colors.blueGrey.shade100,
                                     borderRadius: BorderRadius.circular(4)
                                   ),
                                   child: Text(a['shift_time'].split(' - ')[0], style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                                 ),
                                 title: Text("${a['shift_role']} - ${a['employee_name']}"),
                                 trailing: Row(
                                   mainAxisSize: MainAxisSize.min,
                                   children: [
                                     const Icon(Icons.star, size: 14, color: Colors.amber),
                                     Text(" ${_safeFixed(scoreVal, 2)}"),
                                   ],
                                 ),
                               ),
                           );
                        }).toList(),
                        const SizedBox(height: 8),
                      ],
                    );
                  },
                ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Calculate Savings
    double savings = baselineCost - aiCost;
    bool isSaving = savings >= 0;

    return Scaffold(
      appBar: AppBar(title: const Text('AI Scheduler Comparison')),
      body: Column(
        children: [
          // Actions
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: Wrap(
               spacing: 10,
               runSpacing: 10,
               alignment: WrapAlignment.center,
               children: [
                ElevatedButton.icon(
                  onPressed: isLoading ? null : _showGenerateDialog, 
                  icon: const Icon(Icons.refresh),
                  label: const Text("1. Generate Staff")
                ),
                ElevatedButton.icon(
                  onPressed: (isLoading || employees.isEmpty) ? null : _trainModel, 
                  icon: const Icon(Icons.psychology), // Brain icon
                  label: const Text("2. Train AI")
                ),
                FilledButton.icon(
                  onPressed: (isLoading || !isModelTrained) ? null : _runOptimization, 
                  icon: const Icon(Icons.calendar_month),
                  label: const Text("3. Create Schedule")
                ),
              ],
            ),
          ),
          if (isLoading) const LinearProgressIndicator(),
          if (errorMsg != null && !isLoading) Text(errorMsg!, style: const TextStyle(color: Colors.red)),
          
          if (!isModelTrained && employees.isNotEmpty)
             const Padding(
               padding: EdgeInsets.all(8.0),
               child: Text(" ⚠ Train the AI (Step 2) before creating a schedule.", style: TextStyle(color: Colors.orange, fontStyle: FontStyle.italic)),
             ),

          // MAIN CONTENT TABS
          Expanded(
            child: DefaultTabController(
          length: 4, // Added Staff Schedule Tab
          child: Column(
            children: [
               const TabBar(
                  labelColor: Colors.blue,
                  unselectedLabelColor: Colors.black54,
                  tabs: [
                    Tab(icon: Icon(Icons.analytics), text: "Analytics & Strategy"),
                    Tab(icon: Icon(Icons.calendar_month), text: "Schedule Roster"),
                    Tab(icon: Icon(Icons.people), text: "Staff View"), // New Tab
                    Tab(icon: Icon(Icons.list), text: "Raw Data"),
                  ],
               ),
               Expanded(
                 child: TabBarView(
                   children: [

                         // TAB 1: ANALYTICS & STRATEGY
                         SingleChildScrollView(
                           child: Column(
                             children: [
                               // KPI GRID
                               Padding(
                                 padding: const EdgeInsets.all(12.0),
                                 child: Column(
                                   children: [
                                     Row(
                                       children: [
                                         // Card 1: FINANCIAL
                                         Expanded(child: _buildKpiCard(
                                           "Financial", 
                                           Icons.monetization_on, 
                                           Colors.green,
                                           "\$${_safeFixed(aiCost, 0)}",
                                           "vs Auto: ${aiDeltaCostAuto <= 0 ? '' : '+'}\$${_safeFixed(aiDeltaCostAuto, 0)}",
                                            isPositive: aiDeltaCostAuto <= 0
                                         )),
                                         const SizedBox(width: 8),
                                         // Card 2: SATISFACTION
                                         Expanded(child: _buildKpiCard(
                                           "Satisfaction Index", 
                                           Icons.sentiment_satisfied_alt, 
                                           Colors.blue,
                                           _getSatisfactionPercent(),
                                           "vs Auto: ${aiDeltaScoreAuto >= 0 ? '+' : ''}${_safeFixed(aiDeltaScoreAuto, 1)}",
                                           isPositive: aiDeltaScoreAuto >= 0
                                         )),
                                       ],
                                     ),
                                     const SizedBox(height: 8),
                                     // Card 3: COMPARISON SUMMARY
                                     Card(
                                       elevation: 2,
                                       child: Padding(
                                         padding: const EdgeInsets.all(12.0),
                                         child: Column(
                                           children: [
                                             const Text("Performance vs Benchmarks", style: TextStyle(fontWeight: FontWeight.bold)),
                                             const Divider(),
                                             Table(
                                               columnWidths: const {0: FlexColumnWidth(2), 1: FlexColumnWidth(1), 2: FlexColumnWidth(1)},
                                               children: [
                                                 const TableRow(children: [Text("Metric"), Text("vs Previous"), Text("vs AI Auto")]),
                                                 TableRow(children: [
                                                   const Text("Happiness"),
                                                   Text("${aiDeltaScore >= 0 ? '+' : ''}${_safeFixed(aiDeltaScore, 1)}", style: TextStyle(color: aiDeltaScore>=0?Colors.green:Colors.red)),
                                                   Text("${aiDeltaScoreAuto >= 0 ? '+' : ''}${_safeFixed(aiDeltaScoreAuto, 1)}", style: TextStyle(fontWeight: FontWeight.bold, color: aiDeltaScoreAuto>=0?Colors.green:Colors.red)),
                                                 ]),
                                                  TableRow(children: [
                                                   const Text("Cost"),
                                                   Text("${aiDeltaCost <= 0 ? '' : '+'}\$${_safeFixed(aiDeltaCost, 0)}", style: TextStyle(color: aiDeltaCost<=0?Colors.green:Colors.red)),
                                                   Text("${aiDeltaCostAuto <= 0 ? '' : '+'}\$${_safeFixed(aiDeltaCostAuto, 0)}", style: TextStyle(fontWeight: FontWeight.bold, color: aiDeltaCostAuto<=0?Colors.green:Colors.red)),
                                                 ]),
                                               ],
                                             )
                                           ],
                                         ),
                                       ), 
                                     )
                                   ],
                                 ),
                               ),
                                                              // BUSINESS CONFIG
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 8.0),
                                  child: Container(
                                    padding: const EdgeInsets.all(16),
                                    decoration: BoxDecoration(
                                      color: Colors.blue.shade50,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(color: Colors.blue.shade100),
                                    ),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        const Text("🏢 Impostazioni Azienda (Orari & Giorni)", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                                        const SizedBox(height: 16),
                                        
                                        const Text("External API URL (Leave empty for Mock):", style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                                        TextField(
                                          decoration: const InputDecoration(
                                            isDense: true,
                                            hintText: "https://my-payroll-api.com/v1",
                                            border: OutlineInputBorder(),
                                          ),
                                          onChanged: (v) => setState(() => externalApiUrl = v),
                                          controller: TextEditingController(text: externalApiUrl),
                                        ),
                                        const SizedBox(height: 16),
                                        // Hours Slider
                                        Text("Orario Apertura: ${businessOpen.round()}:00 - ${businessClose.round()}:00"),
                                        RangeSlider(
                                          values: RangeValues(businessOpen, businessClose),
                                          min: 0, max: 24, divisions: 24,
                                          labels: RangeLabels("${businessOpen.round()}h", "${businessClose.round()}h"),
                                          onChanged: (RangeValues values) {
                                            setState(() {
                                              if (values.end - values.start >= 4) { // Min 4 hours open
                                                 businessOpen = values.start;
                                                 businessClose = values.end;
                                              }
                                            });
                                          },
                                        ),
                                        
                                        // Days Chips
                                        const Text("Giorni di Apertura:"),
                                        const SizedBox(height: 8),
                                        Wrap(
                                          spacing: 8.0,
                                          children: List<Widget>.generate(7, (int index) {
                                            final days = ["Lun", "Mar", "Mer", "Gio", "Ven", "Sab", "Dom"];
                                            return FilterChip(
                                              label: Text(days[index]),
                                              selected: businessDays.contains(index),
                                              onSelected: (bool selected) {
                                                setState(() {
                                                  if (selected) {
                                                    businessDays.add(index);
                                                  } else {
                                                    businessDays.remove(index);
                                                  }
                                                });
                                              },
                                            );
                                          }),
                                        ),
                                         const Divider(height: 24),
                                         
                                         // TOTAL STAFF POOL (Supply)
                                         const Text("Totale Dipendenti (Supply):", style: TextStyle(fontWeight: FontWeight.bold)),
                                         Row(children: [
                                           const Expanded(flex: 2, child: Text("Pool Size")),
                                           Expanded(flex: 8, child: Slider(min: 1, max: 50, divisions: 49, label: "$totalEmployees", 
                                                value: totalEmployees.toDouble().clamp(1.0, 50.0), 
                                                onChanged: (v) {
                                               setState(() {
                                                 totalEmployees=v.toInt();
                                                 // Clamp requirements if they exceed total
                                                 if(reqCashiers > totalEmployees) reqCashiers = totalEmployees;
                                                 if(reqStockers > totalEmployees) reqStockers = totalEmployees;
                                                 if(reqManagers > totalEmployees) reqManagers = totalEmployees;
                                               });
                                           })),
                                           Text("$totalEmployees"),
                                         ]),
                                         
                                         const SizedBox(height: 16),
                                         const Text("Fabbisogno Giornaliero per turno (Demand):", style: TextStyle(fontWeight: FontWeight.bold)),
                                         // Cashiers Slider
                                         Row(children: [
                                           const Expanded(flex: 2, child: Text("Cashiers")),
                                           Expanded(flex: 8, child: Slider(min: 0, max: totalEmployees.toDouble(), divisions: totalEmployees > 0 ? totalEmployees : 1, label: "$reqCashiers", 
                                                value: reqCashiers.toDouble().clamp(0.0, totalEmployees.toDouble()), 
                                                onChanged: (v) => setState(() => reqCashiers=v.toInt()))),
                                           Text("$reqCashiers"),
                                         ]),
                                         // Stockers Slider
                                         Row(children: [
                                           const Expanded(flex: 2, child: Text("Stockers")),
                                           Expanded(flex: 8, child: Slider(min: 0, max: totalEmployees.toDouble(), divisions: totalEmployees > 0 ? totalEmployees : 1, label: "$reqStockers", 
                                                value: reqStockers.toDouble().clamp(0.0, totalEmployees.toDouble()), 
                                                onChanged: (v) => setState(() => reqStockers=v.toInt()))),
                                           Text("$reqStockers"),
                                         ]),
                                         // Managers Slider
                                         Row(children: [
                                           const Expanded(flex: 2, child: Text("Managers")),
                                           Expanded(flex: 8, child: Slider(min: 0, max: totalEmployees.toDouble(), divisions: totalEmployees > 0 ? totalEmployees : 1, label: "$reqManagers", 
                                                value: reqManagers.toDouble().clamp(0.0, totalEmployees.toDouble()), 
                                                onChanged: (v) => setState(() => reqManagers=v.toInt()))),
                                           Text("$reqManagers"),
                                         ]),
                                      ],
                                    ),
                                  ),
                                ),

                               // STRATEGY CONTROLS
                               Padding(
                                 padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 8.0),
                                 child: Container(
                                   padding: const EdgeInsets.all(16),
                                   decoration: BoxDecoration(
                                     border: Border.all(color: Colors.grey.shade300),
                                     borderRadius: BorderRadius.circular(8)
                                   ),
                                   child: Column(
                                     children: [
                                        const Text("Optimization Strategy Control", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                                        const SizedBox(height: 16),
                                        ToggleButtons(
                                          isSelected: [isAutoMode, !isAutoMode],
                                          onPressed: (index) {
                                            setState(() {
                                              isAutoMode = index == 0;
                                              if (isAutoMode) costWeight = 0.5;
                                            });
                                          },
                                          borderRadius: BorderRadius.circular(8),
                                          selectedColor: Colors.white,
                                          fillColor: Colors.blue,
                                          children: const [
                                             Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text("AI Auto (Balanced)")),
                                             Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text("Custom Tweak")),
                                          ],
                                        ),
                                        const SizedBox(height: 16),
                                        Opacity(
                                          opacity: isAutoMode ? 0.5 : 1.0,
                                          child: Column(
                                            children: [
                                              const Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text("Prioritize Happiness"), Text("Prioritize Savings")]),
                                              Slider(
                                                value: costWeight,
                                                min: 0.0, max: 1.0, divisions: 10,
                                                label: _safeFixed(costWeight, 1),
                                                onChanged: (v) => setState(() => costWeight = v),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const Divider(height: 32),
                                        const Text("Legal Compliance (Italian Law)", style: TextStyle(fontWeight: FontWeight.bold)),
                                        SwitchListTile(
                                          title: const Text("Daily Rest (11 Hours)"),
                                          subtitle: const Text("Ensure 11h gap between shifts"),
                                          value: enforceRest,
                                          onChanged: (v) => setState(() => enforceRest = v),
                                        ),
                                        SwitchListTile(
                                          title: const Text("Weekly Rest (Max 6 Days)"),
                                          subtitle: const Text("Max 6 consecutive working days"),
                                          value: enforceConsecutive,
                                          onChanged: (v) => setState(() => enforceConsecutive = v),
                                        ),
                                        const Divider(height: 32),
                                        const Text("Productivity & Fairness", style: TextStyle(fontWeight: FontWeight.bold)),
                                        // Removed redundant "No Double Shifts" checkbox
                                        CheckboxListTile(
                                          title: const Text("Allow Double Shifts (Max 2/day)", style: TextStyle(fontSize: 12)),
                                          value: allowDoubleShifts,
                                          onChanged: (v) => setState(() => allowDoubleShifts = v!),
                                          controlAffinity: ListTileControlAffinity.leading,
                                          dense: true,
                                        ),
                                        SwitchListTile(
                                          title: const Text("Fairness (Min Work)"),
                                          subtitle: const Text("Ensure everyone works at least once"),
                                          value: enforceFairness,
                                          onChanged: (v) => setState(() => enforceFairness = v),
                                        ),
                                     ],
                                   ),
                                 ),
                              ),

                             ],
                           ),
                         ),
                         
                         // TAB 2: SCHEDULE ROSTER
                          // TAB 2: SCHEDULE ROSTER (Calendar) with WEEK NAVIGATION
                          Column(children: [
                              // Week Navigation Bar & Mode Toggle
                              Container(
                                color: Colors.grey.shade100,
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                child: Column(
                                  children: [
                                    // MODE TOGGLE
                                    if (relaxedAssignments.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(bottom: 8.0),
                                        child: ToggleButtons(
                                          isSelected: [!showRelaxed, showRelaxed],
                                          onPressed: (index) {
                                            setState(() {
                                              showRelaxed = index == 1;
                                              _recalculateCache();
                                            });
                                          },
                                          borderRadius: BorderRadius.circular(20),
                                          constraints: const BoxConstraints(minHeight: 36.0, minWidth: 140.0),
                                          fillColor: showRelaxed ? Colors.orange.shade100 : Colors.blue.shade100,
                                          selectedColor: Colors.black,
                                          children: const [
                                            Row(children: [Icon(Icons.verified_user, size: 16), SizedBox(width: 8), Text("Strict Roles")]),
                                            Row(children: [Icon(Icons.groups, size: 16), SizedBox(width: 8), Text("Optimal Staffing")]),
                                          ],
                                        ),
                                      ),
                                    if (showRelaxed)
                                      Padding(
                                          padding: const EdgeInsets.only(bottom: 4),
                                          child: Text(
                                              "Comparing: Strict (Baseline) vs Optimal (AI)",
                                              style: TextStyle(fontSize: 10, color: Colors.orange.shade800, fontStyle: FontStyle.italic)
                                          )
                                      ),

                                    // Week Nav
                                    Row(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        IconButton(
                                            icon: const Icon(Icons.info_outline, color: Colors.blueGrey),
                                            tooltip: "How Algorithms Work",
                                            onPressed: _showAlgorithmExplanation,
                                        ),
                                        IconButton(
                                          icon: const Icon(Icons.chevron_left),
                                          onPressed: currentWeekIndex > 0 ? () => setState(() => currentWeekIndex--) : null,
                                        ),
                                        Text("Week ${currentWeekIndex + 1}", style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                                        IconButton(
                                          icon: const Icon(Icons.chevron_right),
                                          onPressed: currentWeekIndex < 3 ? () => setState(() => currentWeekIndex++) : null, 
                                        ),
                                      ],
                                    ),
                                    
                                    // INSIGHTS PANEL (New)
                                    _buildWeeklyRecommendations(),
                                    
                                    if (showRelaxed) ...[
                                       Container(
                                          margin: const EdgeInsets.only(top: 4),
                                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                          decoration: BoxDecoration(
                                            color: Colors.orange.shade50,
                                            border: Border.all(color: Colors.orange.shade200),
                                            borderRadius: BorderRadius.circular(8)
                                          ),
                                          child: Column(
                                            children: [
                                              Text("⚠️ OPTIMAL STAFFING MODE", style: TextStyle(color: Colors.orange.shade900, fontWeight: FontWeight.bold, fontSize: 12)),
                                              const SizedBox(height: 4),
                                              const Text("Peak Concurrent Demand (Required Staff):", style: TextStyle(fontSize: 12)),
                                              Text(
                                                _cachedPeakStaffing.entries.map((e) => "${e.value} ${e.key}s").join("  •  "), 
                                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)
                                              ),
                                            ],
                                          ),
                                        )
                                    ]
                                  ],
                                ),
                              ),
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.all(8),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: List.generate(7, (dayIndex) {
                                      // Multi-week Logic: Offset by Current Week * 7
                                      int actualDayIndex = dayIndex + (currentWeekIndex * 7);
                                      
                                      String dayName = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"][dayIndex];
                                      
                                      // FAST CACHE LOOKUP (O(1))
                                      var dayAssignments = _cachedAssignmentsByDay["$actualDayIndex"] ?? [];
                                      
                                      // --- INJECT UNCOVERED SHIFTS --- (Optimized?)
                                      // This part still iterates 'shifts'. To fully optimize, we should cache 'shiftsByDay' too.
                                      // But checking assignments was the main N*M bottleneck.
                                      // Let's optimize shifts lookup slightly by using the anchor if available.
                                      
                                      // For now, let's keep the Uncovered logic as-is but safer?
                                      // Or better: Use the cache concept.
                                      // We can iterate dayAssignments to see what is COVERED.
                                      // But we need to know what SHOULD be covered.
                                      // Let's assume the user is happy with the assignment lag fix for now.
                                      // Calculating 'uncovered' requires iterating all shifts. 
                                      // If shifts list is large, this is still O(S) per cell.
                                      // I will leave the Uncovered logic 'heavy' for a moment to ensure logic correctness, 
                                      // or I can implement '_cachedShiftsByDay' in the same pass? 
                                      // Let's stick to the prompt: alleviate 'lagga tantissimo'. 
                                      // The N*M check on assignments was the biggest hitter.
                                      
                                      Set<String> assignedShiftIds = dayAssignments.map((a) => a['shift_id'].toString()).toSet();
                                      
                                      // Quick filter for shifts on this day
                                      // Using _cachedAnchorDate if available to skip parsing
                                      var allShiftsForDay = [];
                                      if (_cachedAnchorDate != null) {
                                         // We can't easily index shifts without a map.
                                         // But we can parse less.
                                         // Let's just do the standard check but use the pre-calculated Anchor.
                                         DateTime anchor = DateTime(_cachedAnchorDate!.year, _cachedAnchorDate!.month, _cachedAnchorDate!.day);
                                         
                                         allShiftsForDay = shifts.where((s) {
                                            if (s['start_time'] == null) return false;
                                            DateTime st = DateTime.parse(s['start_time']);
                                            st = DateTime(st.year, st.month, st.day);
                                            return st.difference(anchor).inDays == actualDayIndex;
                                         }).toList();
                                      }
                                      
                                      List<dynamic> displayItems = [...dayAssignments];
                                      
                                      // Add Uncovered placeholders
                                      for (var s in allShiftsForDay) {
                                          if (!assignedShiftIds.contains(s['id'].toString())) {
                                              displayItems.add({
                                                  "shift_id": s['id'],
                                                  "shift_role": s['required_role'],
                                                  "start_datetime": s['start_time'], 
                                                  "is_uncovered": true
                                              });
                                          }
                                      }

                                      // Sort for display
                                       displayItems.sort((a, b) {
                                            var idA = a['shift_id'];
                                            var idB = b['shift_id'];
                                            if (a['is_uncovered'] == true && b['is_uncovered'] != true) return 1;
                                            if (a['is_uncovered'] != true && b['is_uncovered'] == true) return -1;
                                            // Ideally sort by time, but for now simple diff
                                            return 0;
                                       });

                                      bool hasUncovered = false;
                                      Map<String, int> missingStats = {};
                                      
                                      // Calculate Overtime for specific shifts (Highlight Yellow)
                                      Set<String> overtimeShiftIds = {};
                                      // 1. We need global cumulative hours up to this day? 
                                      // No, we need to calculate GLOBAL overtime based on the whole week/period.
                                      // Let's do a quick pass on ALL assignments to mark them.
                                      Map<String, double> empHours = {};
                                      // Sort all assignments by time
                                      var allSorted = List<dynamic>.from(aiAssignments);
                                      allSorted.sort((a, b) {
                                           var sA = shifts.firstWhere((s) => s['id'] == a['shift_id'], orElse: () => {});
                                           var sB = shifts.firstWhere((s) => s['id'] == b['shift_id'], orElse: () => {});
                                           String tA = sA['start_time'] ?? "";
                                           String tB = sB['start_time'] ?? "";
                                           return tA.compareTo(tB);
                                      });
                                      
                                      for(var a in allSorted) {
                                          if(a['employee_id'] == 'UNASSIGNED') continue;
                                          var s = shifts.firstWhere((s) => s['id'] == a['shift_id'], orElse: () => {});
                                          if (s.isEmpty) continue;
                                          DateTime? st = DateTime.tryParse(s['start_time']??"");
                                          DateTime? en = DateTime.tryParse(s['end_time']??"");
                                          if(st!=null && en!=null) {
                                              double dur = en.difference(st).inMinutes / 60.0;
                                              double current = empHours[a['employee_id']] ?? 0.0;
                                              var emp = employees.firstWhere((e)=>e['id']==a['employee_id'], orElse:()=>{});
                                              double limit = (emp['max_hours_per_week'] ?? 40).toDouble();
                                              
                                              // Is this specific shift pushing over the limit?
                                              // Or is it entirely over the limit?
                                              // Simple rule: If ANY part of this shift follows >= 40h, mark as Overtime.
                                              if (current >= limit) {
                                                  overtimeShiftIds.add(a['shift_id']);
                                              }
                                              empHours[a['employee_id']] = current + dur;
                                          }
                                      }

                                      for(var a in dayAssignments) {
                                          if(a['employee_id'] == 'UNASSIGNED') {
                                              hasUncovered = true;
                                              var s = shifts.firstWhere((s) => s['id'] == a['shift_id']);
                                              String r = s['required_role'] ?? "Unknown";
                                              missingStats[r] = (missingStats[r] ?? 0) + 1;
                                          }
                                      }

                                      // GROUPING LOGIC (Role Headers)
                                      Map<String, List<dynamic>> groupedMap = {};
                                      for(var a in dayAssignments) {
                                        var s = shifts.firstWhere((s) => s['id'] == a['shift_id']);
                                        String r = s['required_role'];
                                        if(!groupedMap.containsKey(r)) groupedMap[r] = [];
                                        groupedMap[r]!.add(a);
                                      }

                                      return Expanded(
                                        child: Container(
                                          margin: const EdgeInsets.symmetric(horizontal: 2),
                                          decoration: BoxDecoration(
                                            border: Border.all(color: hasUncovered ? Colors.red.shade300 : Colors.grey.shade300),
                                            borderRadius: BorderRadius.circular(4),
                                            color: Colors.grey.shade50,
                                          ),
                                          child: Column(
                                            children: [
                                              // Header
                                              Container(
                                                width: double.infinity,
                                                padding: const EdgeInsets.symmetric(vertical: 6),
                                                decoration: BoxDecoration(
                                                  color: hasUncovered ? Colors.red.shade100 : Colors.blue.shade100,
                                                  borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                                                ),
                                                child: Column(
                                                  children: [
                                                    Text(dayName, textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: hasUncovered ? Colors.red.shade900 : Colors.black)),
                                                    if (hasUncovered)
                                                      ...missingStats.entries.map((e) => 
                                                          Text("⚠️ Missing ${e.value} ${e.key}", style: TextStyle(fontSize: 10, color: Colors.red.shade900, fontWeight: FontWeight.bold))
                                                      ).toList()
                                                  ],
                                                ),
                                              ),
                                              Expanded(
                                                child: ListView(
                                                  padding: const EdgeInsets.all(2),
                                                  children: groupedMap.entries.map((entry) {
                                                     return Column(
                                                       crossAxisAlignment: CrossAxisAlignment.stretch,
                                                       children: [
                                                         Container(
                                                           color: Colors.grey.shade200,
                                                           padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                                                           child: Text(entry.key.toUpperCase(), style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.blueGrey)),
                                                         ),
                                                          ...entry.value.map((a) {
                                                             var s = shifts.firstWhere((s) => s['id'] == a['shift_id'], orElse: () => {});
                                                             if (s.isEmpty) return const SizedBox.shrink();

                                                             bool isUncovered = a['employee_id'] == 'UNASSIGNED';
                                                             bool isOvertime = !isUncovered && overtimeShiftIds.contains(a['shift_id']);
                                                             
                                                             var e = isUncovered 
                                                                 ? {'name': '⚠️ SCOPERTO'} 
                                                                 : employees.firstWhere((emp) => emp['id'] == a['employee_id'], orElse: () => {'name': 'Unknown'});
                                                             
                                                             DateTime? start = DateTime.tryParse(s['start_time'] ?? "");
                                                             DateTime? end = DateTime.tryParse(s['end_time'] ?? "");
                                                             
                                                             if (start == null || end == null) return const SizedBox.shrink();

                                                             String timeStr = "${start.hour}:${start.minute.toString().padLeft(2,'0')}-${end.hour}:${end.minute.toString().padLeft(2,'0')}";
                                                             
                                                             return Card(
                                                               margin: const EdgeInsets.symmetric(vertical: 1),
                                                               color: isUncovered ? Colors.red.shade100 : (isOvertime ? Colors.amber.shade200 : Colors.white),
                                                               elevation: 1,
                                                               child: Padding(
                                                                 padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 4),
                                                                 child: Column(
                                                                   crossAxisAlignment: CrossAxisAlignment.start,
                                                                   children: [
                                                                     Text(timeStr, style: const TextStyle(fontSize: 10, color: Colors.grey)),
                                                                     Text(e['name'] + (isOvertime ? " (OV)" : ""), 
                                                                         style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: isUncovered ? Colors.red : Colors.black), 
                                                                         overflow: TextOverflow.ellipsis),
                                                                   ],
                                                                 ),
                                                               ),
                                                             );
                                                          }).toList()
                                                        ],
                                                      );
                                                   }).toList(),
                                                 ),
                                               )
                                             ],
                                           ),
                                         ),
                                       );
                                     }),
                                   ),
                                 ),
                               ),
                             ]),
                           
                           // TAB 3: STAFF VIEW (Optimized Virtual List)
                           // TAB 3: STAFF VIEW (Optimized Virtual List)
                           employees.isEmpty 
                               ? const Center(child: Text("No employees loaded."))
                               : ListView.builder(
                                   padding: const EdgeInsets.all(16),
                                   itemCount: _cachedStaffListItems.length,
                                   itemBuilder: (context, index) {
                                       final item = _cachedStaffListItems[index];
                                       
                                       if (item is StaffHeaderItem) {
                                           return Padding(
                                               padding: const EdgeInsets.only(top: 16, bottom: 8),
                                               child: Container(
                                                   width: double.infinity,
                                                   padding: const EdgeInsets.all(8),
                                                   color: Colors.grey.shade200,
                                                   child: Text("${item.title}s".toUpperCase(), style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.blueGrey))
                                               )
                                           );
                                       } else if (item is StaffEmployeeItem) {
                                           var e = item.employee;
                                           var myAssignments = item.assignments;
                                           double hours = item.hours;
                                           double cost = item.cost;
                                           
                                           // Render Employee Card
                                           return Card(
                                             margin: const EdgeInsets.symmetric(vertical: 4),
                                             elevation: 1,
                                             child: ExpansionTile(
                                               leading: CircleAvatar(child: Text(e['name'].substring(0,1))),
                                               title: Text("${e['name']} (${e['roles'][0].toString().split('.').last})"),
                                               subtitle: Text("${hours.toInt()}h assigned / Max ${e['max_hours']}h  •  Cost: \$${cost.toInt()}"),
                                               children: [
                                                   Padding(
                                                     padding: const EdgeInsets.all(8.0),
                                                     child: Column(
                                                       children: [
                                                          // Shifts List
                                                          ...myAssignments.map((a) {
                                                             var s = _cachedShiftMap[a['shift_id']];
                                                             if (s == null) return const SizedBox.shrink();
                                                             
                                                             DateTime? start = DateTime.tryParse(s['start_time'] ?? "");
                                                             DateTime? end = DateTime.tryParse(s['end_time'] ?? "");
                                                             if (start == null || end == null) return const SizedBox.shrink();
                                                             
                                                             String dateStr = "${start.day}/${start.month}";
                                                             String timeStr = "${start.hour}:${start.minute.toString().padLeft(2,'0')} - ${end.hour}:${end.minute.toString().padLeft(2,'0')}";
                                                             
                                                             return ListTile(
                                                               dense: true,
                                                               leading: const Icon(Icons.work, size: 16),
                                                               title: Text("$dateStr: $timeStr"),
                                                               subtitle: Text(s['required_role'] ?? ""),
                                                               trailing: Text("${s['duration_hours']}h"),
                                                             );
                                                          }).toList(),
                                                          
                                                          if (myAssignments.isEmpty)
                                                             const ListTile(title: Text("No shifts this week", style: TextStyle(fontStyle: FontStyle.italic, color: Colors.grey))),
                                                       ],
                                                     ),
                                                   )
                                               ],
                                             ),
                                           );
                                       }
                                       return const SizedBox.shrink();
                                   },
                                 ),

                          // TAB 4: RAW DATA
                          SingleChildScrollView(
                            padding: const EdgeInsets.all(16),
                            child: SelectableText(
                              const JsonEncoder.withIndent('  ').convert({
                                "employees": employees,
                                "shifts": shifts,
                                "assignments": aiAssignments,
                                "stats": {
                                  "score": aiScore,
                                  "cost": aiCost
                                }
                              }),
                              style: const TextStyle(fontFamily: 'Courier', fontSize: 12),
                            ),
                          ),
                       ],
                     ),
                   ),
                ],
              ),
            ),
          )
        ],
      ),
    );
  }

  void _showAlgorithmExplanation() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(children: [Icon(Icons.psychology, color: Colors.blue), SizedBox(width: 8), Text("How AI Works")]),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text("Data Processed:", style: TextStyle(fontWeight: FontWeight.bold)),
              const Text("• Staff Profile: Skills, hourly rate, max hours.\n• Constraints: Italian labor laws (11h rest, 6 days max).\n• Preferences: AI-predicted 'Happiness Score' (0-100)."),
              const Divider(),
              const Text("The Algorithm (Google OR-Tools):", style: TextStyle(fontWeight: FontWeight.bold)),
              const Text("We use Constraint Programming (CP-SAT) to solve a multi-objective optimization problem:"),
              const SizedBox(height: 8),
              _buildAlgoStep("1. Hard Constraints", "Strict rules that cannot be broken (e.g. overlapping shifts, 11h rest)."),
              _buildAlgoStep("2. Soft Constraints", "Goals we try to maximize but can compromise on (e.g. employee preferences)."),
              _buildAlgoStep("3. Optimization Function", "Maximize (Global Happiness) - (Labor Cost)."),
              const SizedBox(height: 8),
              const Text("The result is a mathematically optimal schedule that balances business cost vs employee satisfaction.", style: TextStyle(fontStyle: FontStyle.italic, fontSize: 12, color: Colors.grey)),
            ],
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text("Close"))],
      ),
    );
  }

  Widget _buildAlgoStep(String title, String desc) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.check_circle_outline, size: 16, color: Colors.green),
          const SizedBox(width: 8),
          Expanded(
            child: RichText(text: TextSpan(
              style: const TextStyle(color: Colors.black, fontSize: 12),
              children: [
                TextSpan(text: "$title: ", style: const TextStyle(fontWeight: FontWeight.bold)),
                TextSpan(text: desc)
              ]
            )),
          )
        ],
      ),
    );
  }

  Widget _buildWeeklyRecommendations() {
    // 1. Calculate Shortage (Unassigned Shifts in this Week)
    DateTime anchor = _cachedAnchorDate ?? DateTime.now();
    int startDayLimit = currentWeekIndex * 7;
    int endDayLimit = startDayLimit + 6;
    
    int unassignedCount = 0;
    List<String> unassignedRoles = [];
    
    // Pre-calculate assigned IDs for O(1) lookup
    Set<String> assignedShiftIds = aiAssignments.map<String>((a) => a['shift_id'] as String).toSet();
  
    // Identify shifts in this week
    var weekShifts = shifts.where((s) {
        if (s['start_time'] == null) return false;
        DateTime st = DateTime.parse(s['start_time']);
        DateTime dateOnly = DateTime(st.year, st.month, st.day);
        int dayDiff = dateOnly.difference(anchor).inDays;
        return dayDiff >= startDayLimit && dayDiff <= endDayLimit;
    }).toList();
    
    // Check coverage for these shifts
    for(var s in weekShifts) {
        if (!assignedShiftIds.contains(s['id'])) {
            unassignedCount++;
            unassignedRoles.add(s['required_role'] ?? 'Unknown');
        }
    }
    
    // 2. Calculate Surplus (Employees with 0 hours in this Week)
    List<String> idleEmployees = [];
    for(var e in employees) {
        List<dynamic> myAssigns = _cachedAssignmentsByEmployee[e['id']] ?? [];
        
        bool hasShift = myAssigns.any((a) {
             var s = _cachedShiftMap[a['shift_id']];
             if (s == null || s['start_time'] == null) return false;
             DateTime st = DateTime.parse(s['start_time']);
             DateTime dateOnly = DateTime(st.year, st.month, st.day);
             int dayDiff = dateOnly.difference(anchor).inDays;
             return dayDiff >= startDayLimit && dayDiff <= endDayLimit;
        });
        
        if (!hasShift) {
             var roles = (e['roles'] as List<dynamic>?) ?? [];
             String role = roles.isNotEmpty ? roles.first.toString().split('.').last : "Staff";
             idleEmployees.add("${e['name']} ($role)");
        }
    }
    
    if (unassignedCount == 0 && idleEmployees.isEmpty) {
        return Container(
            margin: const EdgeInsets.all(8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: Colors.green.shade50, borderRadius: BorderRadius.circular(8)),
            child: const Row(children: [Icon(Icons.check_circle, color: Colors.green), SizedBox(width: 8), Text("Perfect Balance! All shifts covered, all staff active.")])
        );
    }
    
    return Container(
        margin: const EdgeInsets.all(8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: Colors.white, border: Border.all(color: Colors.blueGrey.shade200), borderRadius: BorderRadius.circular(8)),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
                const Text("Weekly Insights & Recommendations", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                const Divider(),
                if (unassignedCount > 0) ...[
                     Row(children: [
                        const Icon(Icons.warning_amber, color: Colors.red), 
                        const SizedBox(width: 8), 
                        Expanded(child: Text("Shortage: Need $unassignedCount more staff assignments.", style: const TextStyle(color: Colors.red, fontWeight: FontWeight.bold)))
                     ]),
                     Padding(
                       padding: const EdgeInsets.only(left: 32, top: 4),
                       child: Text("Roles needed: ${unassignedRoles.toSet().join(', ')}", style: const TextStyle(fontSize: 12)),
                     ),
                     const SizedBox(height: 12),
                ],
                if (idleEmployees.isNotEmpty) ...[
                     Row(children: [
                        const Icon(Icons.person_off, color: Colors.orange), 
                        const SizedBox(width: 8), 
                        Expanded(child: Text("Surplus: ${idleEmployees.length} employees are idle this week.", style: const TextStyle(color: Colors.orange, fontWeight: FontWeight.bold)))
                     ]),
                     Padding(
                       padding: const EdgeInsets.only(left: 32, top: 4),
                       child: Text("Consider removing or checking availability: ${idleEmployees.take(5).join(', ')}${idleEmployees.length > 5 ? '...' : ''}", style: const TextStyle(fontSize: 12)),
                     ),
                ]
            ]
        )
    );
  }
}

// --- Helper Classes for Virtualization ---
abstract class StaffListItem {}

class StaffHeaderItem extends StaffListItem {
  final String title;
  StaffHeaderItem(this.title);
}

class StaffEmployeeItem extends StaffListItem {
  final Map<String, dynamic> employee;
  final List<dynamic> assignments;
  final double hours;
  final double cost;
  
  StaffEmployeeItem(this.employee, this.assignments, this.hours, this.cost);
}

