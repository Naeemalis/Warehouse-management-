import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'pdf_fonts.dart';
import 'attendance_signature_pad.dart';
import 'data/hr_operations.dart';
import 'data/hr_schedule_operations.dart';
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
  final payrollStart = TextEditingController(text: DateTime(DateTime.now().year,DateTime.now().month,1).toIso8601String().substring(0,10));
  final payrollEnd = TextEditingController(text: DateTime.now().toIso8601String().substring(0,10));
  final scheduledDays = TextEditingController(text: '26');
  List<Map<String,Object?>> payrollPeriods = [];
  List<Map<String,Object?>> payrollRecords = [];
  List<Map<String,Object?>> pendingAdvances = [];
  List<Map<String,Object?>> pendingLeaves = [];
  List<Map<String,Object?>> pendingDiscipline = [];
  int? selectedPayrollPeriodId;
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
    employeeNo.dispose(); pin.dispose(); deviceKey.dispose(); deviceLabel.dispose(); payrollStart.dispose(); payrollEnd.dispose(); scheduledDays.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    setState(() => loading = true);
    final values = await Future.wait([
      db.hrEmployees(),
      db.pendingHrDevices(),
      db.hrAttendanceEvents(),
      db.hrPayrollPeriods(),
      db.pendingHrAdvances(),
      db.pendingHrLeaves(),
      db.pendingHrDisciplinaryActions(),
    ]);
    if (!mounted) return;
    setState(() {
      employees = values[0];
      devices = values[1];
      attendance = values[2];
      payrollPeriods = values[3];
      pendingAdvances = values[4];
      pendingLeaves = values[5];
      pendingDiscipline = values[6];
      if(selectedPayrollPeriodId==null && payrollPeriods.isNotEmpty) selectedPayrollPeriodId=payrollPeriods.first['id'] as int;
      loading = false;
    });
    if(selectedPayrollPeriodId!=null) await _loadPayrollRecords(selectedPayrollPeriodId!);
  }

  Future<void> _loadPayrollRecords(int periodId) async {
    final result=await db.hrPayrollRecords(periodId);
    if(mounted)setState(()=>payrollRecords=result);
  }

  void _message(String value) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value)));
  }

  Future<void> _addEmployee() async {
    final no = TextEditingController();
    final name = TextEditingController();
    final phone = TextEditingController();
    final address = TextEditingController();
    final hireDate = TextEditingController(text:DateTime.now().toIso8601String().substring(0,10));
    final job = TextEditingController();
    final rawDb=await db.database;
    final departments=await rawDb.query('departments',orderBy:'name');
    int? departmentId;
    final salary = TextEditingController();
    final newPin = TextEditingController();
    final workLocation = TextEditingController(text:'المقر الرئيسي');
    final workStart = TextEditingController(text:'08:00');
    final workEnd = TextEditingController(text:'16:00');
    String payType = 'monthly';
    final ok = await showDialog<bool>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx,setDialog) => AlertDialog(
        title: Text(tr('إضافة موظف','Add employee','Ajouter un employé')),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller:no,decoration:InputDecoration(labelText:tr('رقم الموظف','Employee number','Numéro employé'))),
          TextField(controller:name,decoration:InputDecoration(labelText:tr('اسم الموظف','Full name','Nom complet'))),
          TextField(controller:phone,keyboardType:TextInputType.phone,decoration:InputDecoration(labelText:tr('الهاتف','Phone','Téléphone'))),
          TextField(controller:address,decoration:InputDecoration(labelText:tr('العنوان','Address','Adresse'))),
          TextField(controller:job,decoration:InputDecoration(labelText:tr('الوظيفة','Job title','Poste'))),
          TextField(controller:hireDate,decoration:InputDecoration(labelText:tr('تاريخ التعيين YYYY-MM-DD','Hire date YYYY-MM-DD','Date d’embauche'))),
          DropdownButtonFormField<int?>(
            value:departmentId,
            decoration:InputDecoration(labelText:tr('القسم','Department','Département')),
            items:[DropdownMenuItem<int?>(value:null,child:Text(tr('بدون قسم','No department','Sans département'))),...departments.map((d)=>DropdownMenuItem<int?>(value:d['id'] as int,child:Text('${d['name']}')))],
            onChanged:(v){departmentId=v;},
          ),
          DropdownButtonFormField<String>(
            value:payType,
            decoration:InputDecoration(labelText:tr('نوع الراتب','Pay type','Type de rémunération')),
            items:[DropdownMenuItem(value:'monthly',child:Text(tr('شهري','Monthly','Mensuel'))),DropdownMenuItem(value:'daily',child:Text(tr('يومي','Daily','Journalier')))],
            onChanged:(v){if(v!=null)setDialog(()=>payType=v);},
          ),
          TextField(controller:salary,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('قيمة الراتب','Salary amount','Montant du salaire'))),
          TextField(controller:newPin,keyboardType:TextInputType.number,obscureText:true,decoration:InputDecoration(labelText:tr('رمز الحضور (4 أرقام على الأقل)','Attendance PIN (4+ digits)','Code de présence (4 chiffres min.)'))),
          TextField(controller:workLocation,decoration:InputDecoration(labelText:tr('مكان العمل','Work location','Lieu de travail'))),
          TextField(controller:workStart,decoration:InputDecoration(labelText:tr('بداية الدوام HH:MM','Shift start HH:MM','Début HH:MM'))),
          TextField(controller:workEnd,decoration:InputDecoration(labelText:tr('نهاية الدوام HH:MM','Shift end HH:MM','Fin HH:MM'))),
        ])),
        actions:[
          TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ','Save','Enregistrer'))),
        ],
      ),
    ));
    if(ok==true){
      try {
        final employeeId=await db.addHrEmployee(
          employeeNo:no.text,fullName:name.text,attendancePin:newPin.text,
          payType:payType,baseSalaryMinor:_moneyMinor(salary.text),
          phone:phone.text,address:address.text,jobTitle:job.text,departmentId:departmentId,hireDate:hireDate.text.trim(),
        );
        await db.saveHrWorkAssignment(employeeId:employeeId,workLocation:workLocation.text,workStart:workStart.text,workEnd:workEnd.text,workDays:[1,2,3,4,5,6],effectiveFrom:hireDate.text.trim(),createdBy:(widget.currentUser['id'] as num?)?.toInt()??1);
        _message(tr('تمت إضافة الموظف','Employee added','Employé ajouté'));
        await refresh();
      } catch(e) { _message(e.toString()); }
    }
    no.dispose(); name.dispose(); phone.dispose(); address.dispose(); hireDate.dispose(); job.dispose(); salary.dispose(); newPin.dispose(); workLocation.dispose(); workStart.dispose(); workEnd.dispose();
  }


  Future<void> _editEmployeeShift(Map<String,Object?> employee) async {
    final id=employee['id'] as int;
    final empNo=TextEditingController(text:'${employee['employee_no']}');
    final fullName=TextEditingController(text:'${employee['full_name']}');
    final phone=TextEditingController(text:'${employee['phone']??''}');
    final address=TextEditingController(text:'${employee['address']??''}');
    final job=TextEditingController(text:'${employee['job_title']??''}');
    final salary=TextEditingController(text:((employee['base_salary_minor'] as num).toDouble()/1000).toString());
    final assignment=await db.hrCurrentWorkAssignment(id);
    final location=TextEditingController(text:'${assignment?['work_location']??''}');
    final start=TextEditingController(text:'${assignment?['work_start']??'08:00'}');
    final end=TextEditingController(text:'${assignment?['work_end']??'16:00'}');
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(tr('تعديل بيانات الموظف والدوام','Edit employee profile and shift','Modifier profil et horaire')),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        TextField(controller:empNo,decoration:InputDecoration(labelText:tr('رقم الموظف','Employee number','Numéro employé'))),
        TextField(controller:fullName,decoration:InputDecoration(labelText:tr('اسم الموظف','Full name','Nom complet'))),
        TextField(controller:phone,decoration:InputDecoration(labelText:tr('الهاتف','Phone','Téléphone'))),
        TextField(controller:address,decoration:InputDecoration(labelText:tr('العنوان','Address','Adresse'))),
        TextField(controller:job,decoration:InputDecoration(labelText:tr('الوظيفة','Job title','Poste'))),
        TextField(controller:salary,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('الأجر اليومي أو الشهري','Daily or monthly wage','Salaire'))),
        TextField(controller:location,decoration:InputDecoration(labelText:tr('مكان العمل','Work location','Lieu de travail'))),
        TextField(controller:start,decoration:InputDecoration(labelText:tr('بداية الدوام HH:MM','Shift start HH:MM','Début HH:MM'))),
        TextField(controller:end,decoration:InputDecoration(labelText:tr('نهاية الدوام HH:MM','Shift end HH:MM','Fin HH:MM'))),
      ])),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ','Save','Enregistrer')))],
    ));
    if(ok==true){try{await db.updateHrEmployeeProfile(employeeId:id,employeeNo:empNo.text,fullName:fullName.text,phone:phone.text,address:address.text,jobTitle:job.text,departmentId:employee['department_id'] as int?,payType:employee['pay_type'] as String,baseSalaryMinor:_moneyMinor(salary.text));await db.saveHrWorkAssignment(employeeId:id,workLocation:location.text,workStart:start.text,workEnd:end.text,workDays:[1,2,3,4,5,6],effectiveFrom:DateTime.now().toIso8601String().substring(0,10),createdBy:(widget.currentUser['id'] as num?)?.toInt()??1);await refresh();}catch(e){_message(e.toString());}}
    empNo.dispose();fullName.dispose();phone.dispose();address.dispose();job.dispose();salary.dispose();location.dispose();start.dispose();end.dispose();
  }

  Future<void> _archiveEmployee(Map<String,Object?> employee) async {
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(tr('أرشفة الموظف','Archive employee','Archiver employé')),
      content:Text(tr('سيتم إيقاف الموظف ومنع تسجيل حضوره الجديد مع الاحتفاظ بكشوف حسابه ورواتبه السابقة.','The employee will be deactivated while all historical attendance and payroll records are preserved.','Employé désactivé; historique conservé.')),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('تأكيد الأرشفة','Confirm archive','Confirmer')))],
    ));
    if(ok==true){try{await db.deactivateHrEmployee(employee['id'] as int);await refresh();}catch(e){_message(e.toString());}}
  }

  Future<void> _approveMissingCheckout(Map<String,Object?> event) async {
    final id=event['employee_id'] as int;
    final day=(event['event_at'] as String).substring(0,10);
    final shift=await db.hrCurrentWorkAssignment(id);
    final time=TextEditingController(text:'${shift?['work_end']??'16:00'}');
    final reason=TextEditingController(text:tr('تمت مراجعة الدوام والموظف نسي الانصراف','Attendance reviewed; employee forgot checkout','Pointage vérifié; départ oublié'));
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(tr('اعتماد انصراف منسي','Approve missed checkout','Approuver un départ oublié')),
      content:Column(mainAxisSize:MainAxisSize.min,children:[Text('${event['full_name']} · $day'),TextField(controller:time,decoration:InputDecoration(labelText:tr('وقت الانصراف HH:MM','Checkout time HH:MM','Heure HH:MM'))),TextField(controller:reason,decoration:InputDecoration(labelText:tr('سبب الاعتماد','Approval reason','Motif')))]),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('اعتماد','Approve','Approuver')))],
    ));
    if(ok==true){try{final p=time.text.split(':');if(p.length!=2)throw ArgumentError('Use HH:MM');final at=DateTime(int.parse(day.substring(0,4)),int.parse(day.substring(5,7)),int.parse(day.substring(8,10)),int.parse(p[0]),int.parse(p[1]));await db.approveMissingHrCheckout(employeeId:id,checkoutAt:at,approverId:(widget.currentUser['id'] as num?)?.toInt()??1,reason:reason.text);await refresh();}catch(e){_message(e.toString());}}
    time.dispose();reason.dispose();
  }

  Future<void> _generatePayroll() async {
    try {
      final id=await db.generateHrPayroll(
        periodStart:payrollStart.text.trim(),
        periodEnd:payrollEnd.text.trim(),
        scheduledWorkdays:int.parse(scheduledDays.text),
        createdBy:(widget.currentUser['id'] as num?)?.toInt()??1,
      );
      setState(()=>selectedPayrollPeriodId=id);
      await refresh();
      _message(tr('تم إنشاء مسودة كشف الرواتب','Payroll draft generated','Brouillon de paie créé'));
    } catch(e) { _message(e.toString()); }
  }

  Future<void> _approvePayroll() async {
    if(selectedPayrollPeriodId==null)return;
    try {
      await db.approveHrPayrollPeriod(periodId:selectedPayrollPeriodId!,approverId:(widget.currentUser['id'] as num?)?.toInt()??1);
      await refresh();
      _message(tr('تم اعتماد كشف الرواتب وإنشاء القيود المحاسبية','Payroll approved and accounting journals posted','Paie approuvée et écritures comptables enregistrées'));
    } catch(e) { _message(e.toString()); }
  }

  Future<void> _paySalary(Map<String,Object?> record) async {
    final due=(record['net_minor'] as int)-(record['paid_minor'] as int);
    if(due<=0)return;
    final amount=TextEditingController(text:(due/1000).toStringAsFixed(widget.minorDigits));
    final reference=TextEditingController();
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:Text(tr('دفع راتب الموظف','Pay employee salary','Payer le salaire')),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        Text('${record['full_name']} · ${_money(due)}'),
        TextField(controller:amount,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('المبلغ المدفوع','Payment amount','Montant payé'))),
        TextField(controller:reference,decoration:InputDecoration(labelText:tr('رقم المرجع (اختياري)','Reference (optional)','Référence (facultatif)'))),
      ]),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('تأكيد الدفع','Confirm payment','Confirmer le paiement')))],
    ));
    if(ok==true){
      try {
        await db.payHrPayrollRecord(
          payrollRecordId:record['id'] as int,
          amountMinor:_moneyMinor(amount.text),
          paidBy:(widget.currentUser['id'] as num?)?.toInt()??1,
          referenceNo:reference.text.trim().isEmpty?null:reference.text.trim(),
        );
        await refresh();
      } catch(e) { _message(e.toString()); }
    }
    amount.dispose();reference.dispose();
  }

  Future<void> _addAdvance() async {
    if(employees.isEmpty){_message(tr('أضف موظفاً أولاً','Add an employee first','Ajoutez d’abord un employé'));return;}
    int? employeeId;
    final amount=TextEditingController();
    final installment=TextEditingController();
    final reason=TextEditingController();
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setDialog)=>AlertDialog(
      title:Text(tr('تسجيل سلفة موظف','Record employee advance','Enregistrer une avance')),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<int>(
          value:employeeId,
          decoration:InputDecoration(
            labelText:tr('صاحب السلفة','Employee receiving the advance','Employé bénéficiaire'),
            hintText:tr('حدد الموظف صراحةً','Select the employee explicitly','Sélectionnez explicitement l’employé'),
          ),
          items:employees.map((e)=>DropdownMenuItem(
            value:e['id'] as int,
            child:Text('${e['employee_no']} · ${e['full_name']}'),
          )).toList(),
          onChanged:(v)=>setDialog(()=>employeeId=v),
        ),
        TextField(controller:amount,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('قيمة السلفة','Advance amount','Montant de l’avance'))),
        TextField(controller:installment,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('قسط الخصم من كل راتب (اتركه فارغاً للرصيد كاملاً)','Deduction per payroll (blank = full balance)','Retenue par paie (vide = solde total)'))),
        TextField(controller:reason,decoration:InputDecoration(labelText:tr('سبب السلفة','Reason','Motif'))),
      ])),
      actions:[
        TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),
        FilledButton(
          onPressed:employeeId==null?null:()=>Navigator.pop(ctx,true),
          child:Text(tr('إرسال للاعتماد','Submit for approval','Soumettre')),
        ),
      ],
    )));
    if(ok==true){
      final selectedEmployeeId=employeeId;
      if(selectedEmployeeId==null){
        _message(tr('يجب تحديد الموظف صاحب السلفة','Select the employee receiving the advance','Sélectionnez l’employé bénéficiaire'));
      } else {
        try {
          await db.createHrAdvance(employeeId:selectedEmployeeId,amountMinor:_moneyMinor(amount.text),reason:reason.text,installmentMinor:installment.text.trim().isEmpty?0:_moneyMinor(installment.text),createdBy:(widget.currentUser['id'] as num?)?.toInt()??1);
          await refresh();
        } catch(e) { _message(e.toString()); }
      }
    }
    amount.dispose();installment.dispose();reason.dispose();
  }

  Future<void> _addLeave() async {
    if(employees.isEmpty)return;
    int employeeId=employees.first['id'] as int;
    final start=TextEditingController(text:DateTime.now().toIso8601String().substring(0,10));
    final end=TextEditingController(text:DateTime.now().toIso8601String().substring(0,10));
    final reason=TextEditingController();
    String type='annual';
    bool paid=true;
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setDialog)=>AlertDialog(
      title:Text(tr('تسجيل إجازة','Record leave','Enregistrer un congé')),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<int>(value:employeeId,items:employees.map((e)=>DropdownMenuItem(value:e['id'] as int,child:Text('${e['full_name']}'))).toList(),onChanged:(v){if(v!=null)setDialog(()=>employeeId=v);}),
        DropdownButtonFormField<String>(value:type,items:[DropdownMenuItem(value:'annual',child:Text(tr('سنوية','Annual','Annuel'))),DropdownMenuItem(value:'sick',child:Text(tr('مرضية','Sick','Maladie'))),DropdownMenuItem(value:'unpaid',child:Text(tr('بدون راتب','Unpaid','Sans solde'))),DropdownMenuItem(value:'emergency',child:Text(tr('طارئة','Emergency','Urgence')))],onChanged:(v){if(v!=null)setDialog(()=>type=v);}),
        TextField(controller:start,decoration:InputDecoration(labelText:tr('من تاريخ YYYY-MM-DD','Start date YYYY-MM-DD','Date de début'))),
        TextField(controller:end,decoration:InputDecoration(labelText:tr('إلى تاريخ YYYY-MM-DD','End date YYYY-MM-DD','Date de fin'))),
        CheckboxListTile(value:paid,onChanged:(v)=>setDialog(()=>paid=v??false),title:Text(tr('إجازة مدفوعة','Paid leave','Congé payé'))),
        TextField(controller:reason,decoration:InputDecoration(labelText:tr('السبب','Reason','Motif'))),
      ])),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ للاعتماد','Submit','Soumettre')))],
    )));
    if(ok==true){try{await db.createHrLeave(employeeId:employeeId,leaveType:type,startDate:start.text,endDate:end.text,paid:paid,reason:reason.text,createdBy:(widget.currentUser['id'] as num?)?.toInt()??1);await refresh();}catch(e){_message(e.toString());}}
    start.dispose();end.dispose();reason.dispose();
  }

  Future<void> _addDisciplinary() async {
    if(employees.isEmpty)return;
    int employeeId=employees.first['id'] as int;
    String type='warning';
    final reason=TextEditingController();
    final amount=TextEditingController();
    final date=TextEditingController(text:DateTime.now().toIso8601String().substring(0,10));
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setDialog)=>AlertDialog(
      title:Text(tr('تسجيل مخالفة أو إنذار','Record disciplinary action','Enregistrer une sanction')),
      content:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<int>(value:employeeId,items:employees.map((e)=>DropdownMenuItem(value:e['id'] as int,child:Text('${e['full_name']}'))).toList(),onChanged:(v){if(v!=null)setDialog(()=>employeeId=v);}),
        DropdownButtonFormField<String>(value:type,items:[DropdownMenuItem(value:'warning',child:Text(tr('إنذار','Warning','Avertissement'))),DropdownMenuItem(value:'penalty',child:Text(tr('جزاء مالي','Financial penalty','Sanction financière'))),DropdownMenuItem(value:'other',child:Text(tr('إجراء آخر','Other action','Autre mesure')))],onChanged:(v){if(v!=null)setDialog(()=>type=v);}),
        TextField(controller:date,decoration:InputDecoration(labelText:tr('التاريخ YYYY-MM-DD','Date YYYY-MM-DD','Date'))),
        if(type=='penalty')TextField(controller:amount,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('قيمة الجزاء','Penalty amount','Montant de la pénalité'))),
        TextField(controller:reason,decoration:InputDecoration(labelText:tr('سبب المخالفة','Reason','Motif'))),
      ])),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('إرسال للاعتماد','Submit','Soumettre')))],
    )));
    if(ok==true){try{await db.createHrDisciplinaryAction(employeeId:employeeId,actionType:type,reason:reason.text,actionDate:date.text,penaltyMinor:type=='penalty'?_moneyMinor(amount.text):0,createdBy:(widget.currentUser['id'] as num?)?.toInt()??1);await refresh();}catch(e){_message(e.toString());}}
    reason.dispose();amount.dispose();date.dispose();
  }

  Future<void> _addSalaryComponent() async {
    if(employees.isEmpty)return;
    int employeeId=employees.first['id'] as int;
    String type='allowance';
    bool recurring=true;
    final label=TextEditingController();
    final amount=TextEditingController();
    final ok=await showDialog<bool>(context:context,builder:(ctx)=>StatefulBuilder(builder:(ctx,setDialog)=>AlertDialog(
      title:Text(tr('إضافة بدل أو خصم راتب','Add salary allowance or deduction','Ajouter une prime ou retenue')),
      content:Column(mainAxisSize:MainAxisSize.min,children:[
        DropdownButtonFormField<int>(value:employeeId,items:employees.map((e)=>DropdownMenuItem(value:e['id'] as int,child:Text('${e['full_name']}'))).toList(),onChanged:(v){if(v!=null)setDialog(()=>employeeId=v);}),
        DropdownButtonFormField<String>(value:type,items:[DropdownMenuItem(value:'allowance',child:Text(tr('بدل / إضافة','Allowance','Prime'))),DropdownMenuItem(value:'deduction',child:Text(tr('خصم','Deduction','Retenue')))],onChanged:(v){if(v!=null)setDialog(()=>type=v);}),
        TextField(controller:label,decoration:InputDecoration(labelText:tr('البيان','Description','Libellé'))),
        TextField(controller:amount,keyboardType:const TextInputType.numberWithOptions(decimal:true),decoration:InputDecoration(labelText:tr('المبلغ','Amount','Montant'))),
        CheckboxListTile(value:recurring,onChanged:(v)=>setDialog(()=>recurring=v??false),title:Text(tr('يتكرر كل فترة رواتب','Recurring each payroll','Récurrent à chaque paie'))),
      ]),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:Text(tr('إلغاء','Cancel','Annuler'))),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:Text(tr('حفظ','Save','Enregistrer')))],
    )));
    if(ok==true){try{await db.addHrSalaryComponent(employeeId:employeeId,componentType:type,label:label.text,amountMinor:_moneyMinor(amount.text),recurring:recurring);_message(tr('تم حفظ عنصر الراتب','Salary component saved','Élément de paie enregistré'));}catch(e){_message(e.toString());}}
    label.dispose();amount.dispose();
  }

  Future<void> _decideLeave(Map<String,Object?> leave,bool approve) async {
    try{await db.decideHrLeave(leaveId:leave['id'] as int,approverId:(widget.currentUser['id'] as num?)?.toInt()??1,approve:approve);await refresh();}catch(e){_message(e.toString());}
  }

  Future<void> _decideDiscipline(Map<String,Object?> action,bool approve) async {
    try{await db.decideHrDisciplinaryAction(actionId:action['id'] as int,approverId:(widget.currentUser['id'] as num?)?.toInt()??1,approve:approve);await refresh();}catch(e){_message(e.toString());}
  }

  String _ledgerLabel(String type) {
    const labels = {
      'advance_issued': ['سلفة مصروفة','Advance issued','Avance versée'],
      'advance_recovered': ['استرداد سلفة','Advance recovered','Remboursement avance'],
      'salary_accrued': ['راتب مستحق','Salary accrued','Salaire dû'],
      'salary_paid': ['راتب مدفوع','Salary paid','Salaire payé'],
    };
    final values = labels[type];
    if (values == null) return type;
    final index = widget.language == 'ar' ? 0 : (widget.language == 'fr' ? 2 : 1);
    return values[index];
  }

  pw.Widget _employeePdfLabelValue(String label, Object? value, {bool valueIsRtl = false, pw.TextStyle? style}) {
    final rtl = widget.language == 'ar';
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Directionality(
        textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.SizedBox(
              width: 112,
              child: pw.Directionality(
                textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
                child: pw.Text(label, textAlign: rtl ? pw.TextAlign.right : pw.TextAlign.left, style: style),
              ),
            ),
            pw.SizedBox(width: 8),
            pw.Expanded(
              child: pw.Directionality(
                textDirection: valueIsRtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
                child: pw.Text(value?.toString() ?? '',
                  textAlign: valueIsRtl ? pw.TextAlign.right : pw.TextAlign.left, style: style),
              ),
            ),
          ],
        ),
      ),
    );
  }

  pw.Widget _employeePdfCell(Object? value, {pw.TextStyle? style, bool bold = false}) {
    final text = value?.toString() ?? '';
    final hasArabic = RegExp(r'[\u0600-\u06FF]').hasMatch(text);
    return pw.Padding(
      padding: const pw.EdgeInsets.all(5),
      child: pw.Directionality(
        textDirection: hasArabic ? pw.TextDirection.rtl : pw.TextDirection.ltr,
        child: pw.Text(text,
          textAlign: hasArabic ? pw.TextAlign.right : pw.TextAlign.left,
          style: style ?? pw.TextStyle(
            font: bold ? NaeemPdfFonts.bold! : NaeemPdfFonts.regular!, fontSize: 8),
        ),
      ),
    );
  }

  Future<Uint8List> _buildEmployeeLedgerPdf(Map<String,Object?> employee, List<Map<String,Object?>> rows, Map<String,Object?> summary) async {
    await NaeemPdfFonts.load();
    final profile = await db.companyProfile();
    final debit = rows.fold<int>(0, (sum, row) => sum + ((row['debit_minor'] as num?)?.toInt() ?? 0));
    final credit = rows.fold<int>(0, (sum, row) => sum + ((row['credit_minor'] as num?)?.toInt() ?? 0));
    final balance = credit - debit;
    final rtl = widget.language == 'ar';
    final direction = rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr;
    final title = rtl ? 'كشف حساب الموظف' : (widget.language == 'fr' ? 'Relevé de compte employé' : 'Employee Account Statement');
    final pdf = pw.Document();
    pdf.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      footer: (context) => pw.Directionality(
        textDirection: pw.TextDirection.ltr,
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          crossAxisAlignment: pw.CrossAxisAlignment.end,
          children: [
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              mainAxisSize: pw.MainAxisSize.min,
              children: [
                pw.Directionality(
                  textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
                  child: pw.Text(rtl ? 'المطوّر' : 'Developer', style: const pw.TextStyle(fontSize: 8)),
                ),
                pw.Text('Naeem Ali Saleh', style: const pw.TextStyle(fontSize: 7)),
                pw.Text('+25377250484 | engnaeemsaleh@gmail.com', style: const pw.TextStyle(fontSize: 7)),
              ],
            ),
            pw.Row(children: [
              pw.Directionality(
                textDirection: direction,
                child: pw.Text(rtl ? 'صفحة' : 'Page', style: const pw.TextStyle(fontSize: 7)),
              ),
              pw.SizedBox(width: 4),
              pw.Text('${context.pageNumber}/${context.pagesCount}', style: const pw.TextStyle(fontSize: 7)),
            ]),
          ],
        ),
      ),
      build: (context) => [
        pw.Directionality(textDirection: direction, child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            if ((profile['company_name'] ?? '').trim().isNotEmpty)
              pw.Center(child: pw.Text(profile['company_name']!, style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 18))),
            if ((profile['company_address'] ?? '').trim().isNotEmpty)
              pw.Center(child: pw.Text(profile['company_address']!, style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 8))),
            if ((profile['company_phone'] ?? '').trim().isNotEmpty)
              pw.Center(child: pw.Text(profile['company_phone']!, style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 8))),
            pw.SizedBox(height: 10),
            pw.Center(child: pw.Text(title, style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 16))),
            pw.SizedBox(height: 8),
            _employeePdfLabelValue(rtl ? 'رقم الموظف' : (widget.language == 'fr' ? 'N° employé' : 'Employee No.'), employee['employee_no'], style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 10)),
            _employeePdfLabelValue(rtl ? 'اسم الموظف' : (widget.language == 'fr' ? 'Nom employé' : 'Employee name'), employee['full_name'], valueIsRtl: rtl, style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 10)),
            _employeePdfLabelValue(rtl ? 'تاريخ الطباعة' : (widget.language == 'fr' ? 'Date d’impression' : 'Print date'), DateTime.now().toIso8601String().substring(0,16), style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 9)),
            _employeePdfLabelValue(rtl ? 'أيام الحضور' : (widget.language == 'fr' ? 'Jours de présence' : 'Attendance days'), summary['attendance_days'] ?? 0, style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 9)),
            _employeePdfLabelValue(rtl ? 'إجمالي السلف المصروفة' : (widget.language == 'fr' ? 'Avances versées' : 'Advances issued'), _money(summary['advance_total_minor']), style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 9)),
            _employeePdfLabelValue(rtl ? 'المسترد من السلف' : (widget.language == 'fr' ? 'Avances récupérées' : 'Advances recovered'), _money(summary['advance_recovered_minor']), style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 9)),
            _employeePdfLabelValue(rtl ? 'رصيد السلف المتبقي' : (widget.language == 'fr' ? 'Solde des avances' : 'Outstanding advances'), _money(summary['advance_balance_minor']), style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 9)),

            pw.SizedBox(height: 10),
            pw.Table(
              border: pw.TableBorder.all(color: PdfColors.grey700, width: 0.5),
              columnWidths: {0: const pw.FlexColumnWidth(1.5), 1: const pw.FlexColumnWidth(3.5), 2: const pw.FlexColumnWidth(1.5), 3: const pw.FlexColumnWidth(1.5)},
              children: [
                pw.TableRow(decoration: const pw.BoxDecoration(color: PdfColors.grey200), children: [
                  for (final label in (rtl ? ['التاريخ','البيان','مدين','دائن'] : (widget.language == 'fr' ? ['Date','Description','Débit','Crédit'] : ['Date','Description','Debit','Credit'])))
                    _employeePdfCell(label, bold: true, style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 8)),
                ]),
                ...rows.map((row) => pw.TableRow(children: [
                  '${row['created_at'] ?? ''}'.split('.').first,
                  '${row['description'] ?? _ledgerLabel('${row['entry_type'] ?? ''}')}',
                  _money(row['debit_minor']),
                  _money(row['credit_minor']),
                ].map((value) => _employeePdfCell(value, style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 7))).toList())),
              ],
            ),
            pw.SizedBox(height: 10),
            _employeePdfLabelValue(rtl ? 'إجمالي المدين' : (widget.language == 'fr' ? 'Total débit' : 'Total debit'), _money(debit), style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 9)),
            _employeePdfLabelValue(rtl ? 'إجمالي الدائن' : (widget.language == 'fr' ? 'Total crédit' : 'Total credit'), _money(credit), style: pw.TextStyle(font: NaeemPdfFonts.regular!, fontSize: 9)),
            _employeePdfLabelValue(rtl ? 'الرصيد (الدائن - المدين)' : (widget.language == 'fr' ? 'Solde (crédit - débit)' : 'Balance (credit - debit)'), _money(balance), style: pw.TextStyle(font: NaeemPdfFonts.bold!, fontSize: 11)),
          ],
        )),
      ],
    ));
    return pdf.save();
  }

  Future<void> _printEmployeeLedger(Map<String,Object?> employee, List<Map<String,Object?>> rows, Map<String,Object?> summary) async {
    try {
      final bytes = await _buildEmployeeLedgerPdf(employee, rows, summary);
      await Printing.layoutPdf(name: 'employee-ledger-${employee['employee_no'] ?? employee['id']}.pdf', onLayout: (_) => bytes);
    } catch (e) {
      _message('${tr('تعذر إنشاء كشف الحساب','Could not create employee statement','Impossible de créer le relevé')}: $e');
    }
  }
  Future<void> _showEmployeeLedger(Map<String,Object?> employee) async {
    final employeeId=employee['id'] as int;
    final values=await Future.wait([
      db.hrEmployeeLedger(employeeId),
      db.hrEmployeeAccountSummary(employeeId),
    ]);
    final rows=values[0] as List<Map<String,Object?>>;
    final summary=values[1] as Map<String,Object?>;
    if(!mounted)return;
    await showDialog<void>(context:context,builder:(ctx)=>AlertDialog(
      title:Text('${tr('كشف حساب الموظف','Employee ledger','Grand livre employé')}: ${employee['full_name']}'),
      content:SizedBox(width:480,height:520,child:Column(children:[
        Wrap(spacing:8,runSpacing:8,children:[
          _employeeSummaryChip(tr('أيام الحضور','Attendance days','Jours de présence'), '${summary['attendance_days'] ?? 0}'),
          _employeeSummaryChip(tr('إجمالي السلف','Advances issued','Avances versées'), _money(summary['advance_total_minor'])),
          _employeeSummaryChip(tr('المسترد','Recovered','Récupéré'), _money(summary['advance_recovered_minor'])),
          _employeeSummaryChip(tr('المتبقي','Outstanding','Restant'), _money(summary['advance_balance_minor'])),
        ]),
        const Divider(),
        Expanded(child:rows.isEmpty?Center(child:Text(tr('لا توجد حركات مالية','No financial entries','Aucune écriture financière'))):ListView(children:rows.map((r)=>ListTile(
          dense:true,title:Text('${r['description']}'),
          subtitle:Text('${r['created_at']} · ${r['entry_type']}'),
          trailing:Text('${_money(r['debit_minor'])} / ${_money(r['credit_minor'])}'),
        )).toList())),
      ])),
      actions:[
        OutlinedButton.icon(onPressed:()=>_printEmployeeLedger(employee,rows,summary),icon:const Icon(Icons.print),label:Text(tr('طباعة الكشف','Print statement','Imprimer le relevé'))),
        TextButton(onPressed:()=>Navigator.pop(ctx),child:Text(tr('إغلاق','Close','Fermer'))),
      ],
    ));
  }

  Widget _employeeSummaryChip(String label, String value) => Chip(
    label:Text('$label: $value'),
    visualDensity:VisualDensity.compact,
  );

  Future<void> _approveAdvance(Map<String,Object?> advance) async {
    try {
      await db.approveHrAdvance(advanceId:advance['id'] as int,approverId:(widget.currentUser['id'] as num?)?.toInt()??1);
      await refresh();
      _message(tr('اعتمدت السلفة وسجلت خروجاً من الصندوق','Advance approved and cashbox outflow recorded','Avance approuvée et sortie de caisse enregistrée'));
    } catch(e) { _message(e.toString()); }
  }

  Future<void> _closePayroll() async {
    if(selectedPayrollPeriodId==null)return;
    try {
      await db.closeHrPayrollPeriod(periodId:selectedPayrollPeriodId!,closedBy:(widget.currentUser['id'] as num?)?.toInt()??1);
      await refresh();
      _message(tr('أغلقت فترة الرواتب','Payroll period closed','Période de paie clôturée'));
    } catch(e) { _message(e.toString()); }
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
    final signatureData = await showAttendanceSignatureDialog(
      context,
      title: type == 'check_in'
          ? tr('توقيع إثبات الحضور','Sign to confirm attendance','Signer pour confirmer la présence')
          : tr('توقيع إثبات الانصراف','Sign to confirm departure','Signer pour confirmer le départ'),
      language: widget.language,
    );
    if (signatureData == null) return;
    try {
      final result = await db.recordHrAttendance(
        employeeNo:employeeNo.text,pin:pin.text,deviceKey:deviceKey.text,eventType:type,signatureData:signatureData,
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
            Text(tr('الرواتب وكشوف المستحقات','Payroll and employee dues','Paie et soldes des employés'),style:Theme.of(context).textTheme.titleMedium),
            const SizedBox(height:8),
            Row(children:[
              Expanded(child:TextField(controller:payrollStart,decoration:InputDecoration(labelText:tr('من تاريخ','From','Du')))),
              const SizedBox(width:8),
              Expanded(child:TextField(controller:payrollEnd,decoration:InputDecoration(labelText:tr('إلى تاريخ','To','Au')))),
            ]),
            TextField(controller:scheduledDays,keyboardType:TextInputType.number,decoration:InputDecoration(labelText:tr('أيام العمل المجدولة في الفترة','Scheduled working days in period','Jours ouvrés prévus'))),
            const SizedBox(height:8),
            Wrap(spacing:8,runSpacing:8,children:[
              OutlinedButton.icon(onPressed:_addLeave,icon:const Icon(Icons.event_available),label:Text(tr('إضافة إجازة','Add leave','Ajouter congé'))),
              OutlinedButton.icon(onPressed:_addDisciplinary,icon:const Icon(Icons.gavel),label:Text(tr('مخالفة / إنذار','Discipline','Discipline'))),
              OutlinedButton.icon(onPressed:_addSalaryComponent,icon:const Icon(Icons.add_card),label:Text(tr('بدل / خصم راتب','Allowance / deduction','Prime / retenue'))),
            ]),
            Wrap(spacing:8,runSpacing:8,children:[
              FilledButton.icon(onPressed:_generatePayroll,icon:const Icon(Icons.calculate),label:Text(tr('إنشاء كشف الرواتب','Generate payroll','Générer la paie'))),
              OutlinedButton.icon(onPressed:_addAdvance,icon:const Icon(Icons.payments_outlined),label:Text(tr('تسجيل سلفة','Record advance','Enregistrer avance'))),
            ]),
            if(payrollPeriods.isNotEmpty)...[
              const Divider(),
              DropdownButtonFormField<int>(
                value:selectedPayrollPeriodId,
                decoration:InputDecoration(labelText:tr('فترة الرواتب','Payroll period','Période de paie')),
                items:payrollPeriods.map((p)=>DropdownMenuItem(value:p['id'] as int,child:Text('${p['period_start']} — ${p['period_end']} · ${p['status']}'))).toList(),
                onChanged:(v)async{if(v!=null){setState(()=>selectedPayrollPeriodId=v);await _loadPayrollRecords(v);}},
              ),
              const SizedBox(height:8),
              Wrap(spacing:8,children:[
                FilledButton(onPressed:payrollPeriods.firstWhere((p)=>p['id']==selectedPayrollPeriodId)['status']=='draft'?_approvePayroll:null,child:Text(tr('اعتماد الكشف','Approve payroll','Approuver la paie'))),
                OutlinedButton(onPressed:payrollPeriods.firstWhere((p)=>p['id']==selectedPayrollPeriodId)['status']=='approved'?_closePayroll:null,child:Text(tr('إغلاق الفترة بعد السداد','Close paid period','Clôturer la période payée'))),
              ]),
              ...payrollRecords.map((r){
                final due=(r['net_minor'] as int)-(r['paid_minor'] as int);
                return ListTile(
                  contentPadding:EdgeInsets.zero,
                  title:Text('${r['full_name']} · ${r['employee_no']}'),
                  subtitle:Text('${tr('الصافي','Net','Net')}: ${_money(r['net_minor'])} · ${tr('المدفوع','Paid','Payé')}: ${_money(r['paid_minor'])} · ${tr('المتبقي','Remaining','Restant')}: ${_money(due)}'),
                  trailing:due>0&&['approved','paid'].contains(r['status'])?IconButton(icon:const Icon(Icons.payments),tooltip:tr('دفع الراتب','Pay salary','Payer'),onPressed:()=>_paySalary(r)):Text(r['status'].toString()),
                );
              }),
            ] else Text(tr('لا توجد كشوف رواتب بعد','No payroll periods yet','Aucune période de paie')),
          ]))),
          if(pendingLeaves.isNotEmpty) Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Text(tr('طلبات إجازة بانتظار الاعتماد','Leave requests awaiting approval','Congés en attente'),style:Theme.of(context).textTheme.titleMedium),
            ...pendingLeaves.map((l)=>ListTile(
              contentPadding:EdgeInsets.zero,title:Text('${l['full_name']} · ${l['leave_type']}'),
              subtitle:Text('${l['start_date']} — ${l['end_date']} · ${(l['paid'] as int)==1?tr('مدفوعة','Paid','Payé'):tr('غير مدفوعة','Unpaid','Non payé')}'),
              trailing:Wrap(children:[
                IconButton(icon:const Icon(Icons.check,color:Colors.green),onPressed:()=>_decideLeave(l,true)),
                IconButton(icon:const Icon(Icons.close,color:Colors.red),onPressed:()=>_decideLeave(l,false)),
              ]),
            )),
          ]))),
          if(pendingDiscipline.isNotEmpty) Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Text(tr('مخالفات بانتظار الاعتماد','Disciplinary actions awaiting approval','Sanctions en attente'),style:Theme.of(context).textTheme.titleMedium),
            ...pendingDiscipline.map((a)=>ListTile(
              contentPadding:EdgeInsets.zero,title:Text('${a['full_name']} · ${a['action_type']}'),
              subtitle:Text('${a['reason']} · ${_money(a['penalty_minor'])}'),
              trailing:Wrap(children:[
                IconButton(icon:const Icon(Icons.check,color:Colors.green),onPressed:()=>_decideDiscipline(a,true)),
                IconButton(icon:const Icon(Icons.close,color:Colors.red),onPressed:()=>_decideDiscipline(a,false)),
              ]),
            )),
          ]))),
          if(pendingAdvances.isNotEmpty) Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Text(tr('سلف بانتظار الاعتماد','Advances awaiting approval','Avances en attente'),style:Theme.of(context).textTheme.titleMedium),
            ...pendingAdvances.map((a)=>ListTile(
              contentPadding:EdgeInsets.zero,
              title:Text('${a['full_name']} · ${_money(a['amount_minor'])}'),
              subtitle:Text('${a['reason']} · ${a['advance_date']}'),
              trailing:TextButton(onPressed:()=>_approveAdvance(a),child:Text(tr('اعتماد وصرف','Approve & pay','Approuver et payer'))),
            )),
          ]))),
          Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Text('${tr('الموظفون','Employees','Employés')} (${employees.length})',style:Theme.of(context).textTheme.titleMedium),
            if(employees.isEmpty) Text(tr('لا يوجد موظفون بعد','No employees yet','Aucun employé')),
            ...employees.map((e)=>ListTile(
              contentPadding:EdgeInsets.zero,
              leading:const CircleAvatar(child:Icon(Icons.person)),
              title:Text('${e['full_name']}'),
              subtitle:Text('${e['employee_no']} · ${e['job_title']??''} · ${e['pay_type']=='daily'?tr('يومي','Daily','Journalier'):tr('شهري','Monthly','Mensuel')}'),
              trailing:Wrap(children:[Text(_money(e['base_salary_minor']),style:const TextStyle(fontWeight:FontWeight.w600)),IconButton(tooltip:tr('تعديل بيانات الموظف والدوام','Edit employee','Modifier'),icon:const Icon(Icons.edit),onPressed:()=>_editEmployeeShift(e)),IconButton(tooltip:tr('أرشفة الموظف','Archive employee','Archiver'),icon:const Icon(Icons.person_off),onPressed:()=>_archiveEmployee(e)),IconButton(tooltip:tr('كشف الحساب','Employee ledger','Grand livre'),icon:const Icon(Icons.receipt_long),onPressed:()=>_showEmployeeLedger(e))]),
            )),
          ]))),
          Card(child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Text(tr('سجل الحضور الأخير','Recent attendance','Présences récentes'),style:Theme.of(context).textTheme.titleMedium),
            if(attendance.isEmpty) Text(tr('لا توجد حركات حضور','No attendance events','Aucun pointage')),
            ...attendance.take(30).map((a)=>ListTile(
              dense:true,contentPadding:EdgeInsets.zero,
              title:Text('${a['full_name']} · ${a['event_type']=='check_in'?tr('حضور','Check-in','Arrivée'):tr('انصراف','Check-out','Départ')}'),
              subtitle:Text('${a['event_at']} · ${a['device_label']??a['device_key']} · ${a['source']=='admin_correction'?tr('اعتماد إداري','Admin approved','Validé RH'):tr('تسجيل موظف','Employee punch','Pointage')}'),
              trailing:(a['event_type']=='check_in' && !attendance.any((x)=>x['employee_id']==a['employee_id'] && x['event_type']=='check_out' && (x['event_at'] as String).substring(0,10)==(a['event_at'] as String).substring(0,10)))?TextButton(onPressed:()=>_approveMissingCheckout(a),child:Text(tr('اعتماد الانصراف','Approve checkout','Approuver'))):null,
            )),
          ]))),
        ]),
      ),
    ),
  );
}
