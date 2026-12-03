import 'package:flutter/material.dart';
import 'data/hr_operations.dart';
import 'data/wms_database.dart';

class HrManagementScreen extends StatefulWidget {
  const HrManagementScreen({
    super.key,
    required this.language,
    required this.currentUser,
    required this.currencyCode,
    required this.minorDigits,
  });

  final String language;
  final Map<String,Object?> currentUser;
  final String currencyCode;
  final int minorDigits;

  @override
  State<HrManagementScreen> createState() => _HrManagementScreenState();
}

class _HrManagementScreenState extends State<HrManagementScreen> {
  final db = WmsDatabase.instance;
  final employeeNo = TextEditingController();
  final pin = TextEditingController();
  final deviceKey = TextEditingController(text: 'institution-device-01');
  final deviceLabel = TextEditingController(text: 'Institution attendance device');
  List<Map<String,Object?>> employees = [];
  List<Map<String,Object?>> devices = [];
  List<Map<String,Object?>> attendance = [];
  bool loading = true;

  bool get ar => widget.language == 'ar';
  String tr(String a,String e,String f) => ar ? a : (widget.language == 'fr' ? f : e);
  int get _scale => 1000;
  int _moneyMinor(String raw) {
    final value = double.tryParse(raw.trim().replaceAll(',', '.')) ?? 0;
    return (value * _scale).round();
  }
  String _money(Object? raw) {
    final value = ((raw as num?)?.toDouble() ?? 0) / 1000;
    return '${value.toStringAsFixed(widget.minorDigits)} ${widget.currencyCode}';
  }

  @override
  void initState() { super.initState(); _loadDeviceIdentity(); refresh(); }

  Future<void> _loadDeviceIdentity() async {
    final identity = await db.hrDeviceIdentity();
    if (mounted) setState(() => deviceKey.text = identity);
  }

  @override
  void dispose() {
    employeeNo.dispose(); pin.dispose(); deviceKey.dispose(); deviceLabel.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    setState(() => loading = true);
    final values = await Future.wait([
      db.hrEmployees(),
      db.pendingHrDevices(),
      db.hrAttendanceEvents(),
    ]);
    if (!mounted) return;
    setState(() {
      employees = values[0];
      devices = values[1];
      attendance = values[2];
      loading = false;
    });
  }

  void _message(String value) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value)));
  }

  Future<void> _addEmployee() async {
    final no = TextEditingController();
    final name = TextEditingController();
    final phone = TextEditingController();
    final job = TextEditingController();
    final salary = TextEditingController();
    final newPin = TextEditingController();
    String payType = 'monthly';
    final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx,setDialog) => AlertDialog(
        title: Text(tr('إضافة موظف','Add employee','Ajouter un employé')),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller:no,decoration:InputDecoration(labelText:tr('رقم الموظف','Employee number','Numéro employé'))),
          TextField(controller:name,decoration:InputDecoration(labelText:tr('اسم الموظف','Full name','Nom complet'))),
          TextField(controller:phone,keyboardType:TextInputType.phone,decoration:InputDecoration(labelText:tr('الهاتف','Phone','Téléphone'))),
          TextField(controller:job,decoration:InputDecoration(labelText:tr('الوظيفة','Job title','Poste'))),
          DropdownButtonFormField<String>(
            value:payType,
            decoration:InputDecoration(labelText:tr('نوع الراتب','Pay type','Type de rémunération')),
            items:[DropdownMenuItem(value:'monthly',child:Text(tr('شهري','Monthly','Mensuel'))),DropdownMenuItem(value:'daily',child:Text(tr('يومي','Daily','Journalier')))],
            onChanged:(v){if(v!=null)setDialog(()=>payType=v);},
          ),
          TextField(controller:salary,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('قيمة الراتب','Salary amount','Montant du salaire'))),
          TextField(controller:newPin,keyboardType:TextInputType.number,obscureText:true,decoration:InputDecoration(labelText:tr('رمز الحضور (4 أرقام على الأقل)','Attendance PIN (4+ digits)','Code de présence (4 chiffres min.)'))),
        ])),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ','Save','Enregistrer'))),
        ],
      ),
    ));
    if(ok==true){
      try {
        await db.addHrEmployee(
          employeeNo:no.text,fullName:name.text,attendancePin:newPin.text,
          payType:payType,baseSalaryMinor:_moneyMinor(salary.text),
          phone:phone.text,jobTitle:job.text,
        );
        _message(tr('تمت إضافة الموظف','Employee added','Employé ajouté'));
        await refresh();
      } catch(e) { _message(e.toString()); }
    }
    no.dispose(); name.dispose(); phone.dispose(); job.dispose(); salary.dispose(); newPin.dispose();
  }

  Future<void> _registerDevice() async {
    try {
      await db.registerHrDevice(deviceKey:deviceKey.text,label:deviceLabel.text);
      _message(tr('أرسل الجهاز للاعتماد الإداري قبل استخدامه','Device submitted; administrator approval is required','Appareil soumis : approbation administrateur requise'));
      await refresh();
    } catch(e) { _message(e.toString()); }
  }

  Future<void> _approveDevice(Map<String,Object?> device) async {
    try {
      await db.approveHrDevice(deviceId:device['id'] as int,approverId:(widget.currentUser['id'] as num?)?.toInt()??1);
      _message(tr('تم اعتماد الجهاز','Device approved','Appareil approuvé'));
      await refresh();
    } catch(e) { _message(e.toString()); }
  }

  Future<void> _punch(String type) async {
    try {
      final result = await db.recordHrAttendance(
        employeeNo:employeeNo.text,pin:pin.text,deviceKey:deviceKey.text,eventType:type,
      );
      pin.clear();
      _message('${result['employee_name']} · ${type=='check_in'?tr('تم تسجيل الحضور','Check-in recorded','Arrivée enregistrée'):tr('تم تسجيل الانصراف','Check-out recorded','Départ enregistré')}');
      await refresh();
    } catch(e) { _message(e.toString()); }
  }

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: ar ? TextDirection.rtl : TextDirection.ltr,
    child: Scaffold(
      appBar: AppBar(title:Text(tr('إدارة الموظفين والموارد البشرية','Human Resources','Ressources humaines'))),
      floatingActionButton: FloatingActionButton.extended(
        onPressed:_addEmployee,icon:const Icon(Icons.person_add),label:Text(tr('إضافة موظف','Add employee','Ajouter')),
      ),
      body: loading ? const Center(child:CircularProgressIndicator()) : RefreshIndicator(
        onRefresh:refresh,
        child: ListView(padding:const EdgeInsets.all(12),children:[
          Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Text(tr('تسجيل الحضور والانصراف من جهاز المؤسسة','Attendance from an institution device','Présence depuis un appareil de l’organisation'),style:Theme.of(context).textTheme.titleMedium),
            const SizedBox(height:8),
            TextField(controller:deviceKey,readOnly:true,decoration:InputDecoration(labelText:tr('معرّف تثبيت التطبيق لهذا الجهاز','This installation device ID','Identifiant de cette installation'))),
            TextField(controller:deviceLabel,decoration:InputDecoration(labelText:tr('اسم الجهاز','Device label','Nom de l’appareil'))),
            Align(alignment:AlignmentDirectional.centerEnd,child:TextButton.icon(onPressed:_registerDevice,icon:const Icon(Icons.phonelink_setup),label:Text(tr('تسجيل هذا الجهاز','Register this device','Enregistrer cet appareil')))),
            if(devices.isNotEmpty)...[
              Text(tr('أجهزة بانتظار اعتماد الإدارة','Devices awaiting approval','Appareils en attente d’approbation'),style:Theme.of(context).textTheme.titleSmall),
              ...devices.map((d)=>ListTile(
                contentPadding:EdgeInsets.zero,title:Text('${d['device_label']}'),
                subtitle:Text('${d['device_key']}'),
                trailing:TextButton(onPressed:()=>_approveDevice(d),child:Text(tr('اعتماد','Approve','Approuver'))),
              )),
            ],
            const Divider(),
            TextField(controller:employeeNo,decoration:InputDecoration(labelText:tr('رقم الموظف','Employee number','Numéro employé'))),
            TextField(controller:pin,keyboardType:TextInputType.number,obscureText:true,decoration:InputDecoration(labelText:tr('رمز الموظف السري','Employee PIN','Code PIN'))),
            const SizedBox(height:10),
            Row(children:[
              Expanded(child:FilledButton.icon(onPressed:()=>_punch('check_in'),icon:const Icon(Icons.login),label:Text(tr('تسجيل الحضور','Check in','Arrivée')))),
              const SizedBox(width:8),
              Expanded(child:OutlinedButton.icon(onPressed:()=>_punch('check_out'),icon:const Icon(Icons.logout),label:Text(tr('تسجيل الانصراف','Check out','Départ')))),
            ]),
            const SizedBox(height:4),
            Text(tr('لا يعمل التسجيل إلا بعد اعتماد الجهاز من الإدارة. يحتفظ النظام بوقت العملية والجهاز والموظف.','Punching is enabled only after administrator approval. Each event stores its timestamp, device and employee.','Le pointage est activé après approbation. Chaque opération conserve l’heure, l’appareil et l’employé.'),style:Theme.of(context).textTheme.bodySmall),
          ]))),
          Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Text('${tr('الموظفون','Employees','Employés')} (${employees.length})',style:Theme.of(context).textTheme.titleMedium),
            if(employees.isEmpty) Text(tr('لا يوجد موظفون بعد','No employees yet','Aucun employé')),
            ...employees.map((e)=>ListTile(
              contentPadding:EdgeInsets.zero,
              leading:const CircleAvatar(child:Icon(Icons.person)),
              title:Text('${e['full_name']}'),
              subtitle:Text('${e['employee_no']} · ${e['job_title']??''} · ${e['pay_type']=='daily'?tr('يومي','Daily','Journalier'):tr('شهري','Monthly','Mensuel')}'),
              trailing:Text(_money(e['base_salary_minor']),style:const TextStyle(fontWeight:FontWeight.w600)),
            )),
          ]))),
          Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Text(tr('سجل الحضور الأخير','Recent attendance','Présences récentes'),style:Theme.of(context).textTheme.titleMedium),
            if(attendance.isEmpty) Text(tr('لا توجد حركات حضور','No attendance events','Aucun pointage')),
            ...attendance.take(30).map((a)=>ListTile(
              dense:true,contentPadding:EdgeInsets.zero,
              title:Text('${a['full_name']} · ${a['event_type']=='check_in'?tr('حضور','Check-in','Arrivée'):tr('انصراف','Check-out','Départ')}'),
              subtitle:Text('${a['event_at']} · ${a['device_label']??a['device_key']}'),
            )),
          ]))),
        ]),
      ),
    ),
  );
}
