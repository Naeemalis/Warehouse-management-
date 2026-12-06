import 'package:flutter/material.dart';
import 'attendance_signature_pad.dart';
import 'data/hr_operations.dart';
import 'data/wms_database.dart';

class AttendanceKioskScreen extends StatefulWidget {
  const AttendanceKioskScreen({super.key,required this.language});
  final String language;
  @override
  State<AttendanceKioskScreen> createState()=>_AttendanceKioskScreenState();
}

class _AttendanceKioskScreenState extends State<AttendanceKioskScreen>{
  final db=WmsDatabase.instance;
  final employeeNo=TextEditingController();
  final pin=TextEditingController();
  final deviceKey=TextEditingController();
  final deviceLabel=TextEditingController(text:'Institution attendance terminal');
  bool loading=true;
  bool get ar=>widget.language=='ar';
  String tr(String a,String e,String f)=>ar?a:(widget.language=='fr'?f:e);

  @override void initState(){super.initState();_load();}
  Future<void> _load()async{
    final key=await db.hrDeviceIdentity();
    if(mounted)setState(() { deviceKey.text=key; loading=false; });
  }
  @override void dispose(){employeeNo.dispose();pin.dispose();deviceKey.dispose();deviceLabel.dispose();super.dispose();}

  void _message(String value){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text(value)));}

  Future<void> _register()async{
    try{
      await db.registerHrDevice(deviceKey:deviceKey.text,label:deviceLabel.text);
      _message(tr('تم إرسال الجهاز للاعتماد. يجب على مسؤول الموارد البشرية اعتماده أولاً.','Device submitted for approval. HR must approve it before use.','Appareil soumis à approbation. Les RH doivent l’approuver avant utilisation.'));
    }catch(e){_message(e.toString());}
  }

  Future<void> _punch(String event)async{
    final signatureData = await showAttendanceSignatureDialog(
      context,
      title: event == 'check_in'
          ? tr('توقيع إثبات الحضور','Sign to confirm attendance','Signer pour confirmer la présence')
          : tr('توقيع إثبات الانصراف','Sign to confirm departure','Signer pour confirmer le départ'),
      language: widget.language,
    );
    if (signatureData == null) return;
    try{
      final result=await db.recordHrAttendance(employeeNo:employeeNo.text,pin:pin.text,deviceKey:deviceKey.text,eventType:event,signatureData:signatureData);
      pin.clear();
      _message('${result['employee_name']} · ${event=='check_in'?tr('تم تسجيل الحضور بنجاح','Check-in recorded','Arrivée enregistrée'):tr('تم تسجيل الانصراف بنجاح','Check-out recorded','Départ enregistré')}');
      employeeNo.clear();
    }catch(e){_message(e.toString());}
  }

  @override Widget build(BuildContext context)=>Directionality(
    textDirection:ar?TextDirection.rtl:TextDirection.ltr,
    child:Scaffold(
      appBar:AppBar(title:Text(tr('تسجيل حضور الموظفين','Employee attendance','Pointage des employés'))),
      body:loading?const Center(child:CircularProgressIndicator()):ListView(
        padding:const EdgeInsets.all(16),children:[
          Card(child:Padding(padding:const EdgeInsets.all(16),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Text(tr('جهاز حضور المؤسسة','Organization attendance device','Terminal de présence'),style:Theme.of(context).textTheme.titleMedium),
            TextField(controller:deviceKey,readOnly:true,decoration:InputDecoration(labelText:tr('معرّف الجهاز','Device ID','Identifiant appareil'))),
            TextField(controller:deviceLabel,decoration:InputDecoration(labelText:tr('اسم الجهاز','Device name','Nom de l’appareil'))),
            Align(alignment:AlignmentDirectional.centerEnd,child:TextButton.icon(onPressed:_register,icon:const Icon(Icons.phonelink_setup),label:Text(tr('تسجيل الجهاز للاعتماد','Register device','Enregistrer appareil')))),
          ]))),
          Card(child:Padding(padding:const EdgeInsets.all(16),child:Column(children:[
            const Icon(Icons.fingerprint,size:56),
            Text(tr('أدخل رقم الموظف والرمز السري','Enter employee number and PIN','Saisissez le numéro et le code PIN'),style:Theme.of(context).textTheme.titleMedium),
            TextField(controller:employeeNo,decoration:InputDecoration(labelText:tr('رقم الموظف','Employee number','Numéro employé'))),
            TextField(controller:pin,keyboardType:TextInputType.number,obscureText:true,decoration:InputDecoration(labelText:tr('الرمز السري','PIN','Code PIN'))),
            const SizedBox(height:18),
            Row(children:[
              Expanded(child:FilledButton.icon(onPressed:()=>_punch('check_in'),icon:const Icon(Icons.login),label:Text(tr('حضور','Check in','Arrivée')))),
              const SizedBox(width:10),
              Expanded(child:OutlinedButton.icon(onPressed:()=>_punch('check_out'),icon:const Icon(Icons.logout),label:Text(tr('انصراف','Check out','Départ')))),
            ]),
          ]))),
          Text(tr('لا يمكن تسجيل الحضور إلا من جهاز اعتمدته الإدارة. يسجل النظام وقت العملية وهوية الموظف والجهاز.','Attendance is accepted only from an administrator-approved device. The system records the employee, device and timestamp.','Le pointage est accepté uniquement depuis un appareil approuvé par l’administration. L’employé, l’appareil et l’heure sont enregistrés.')),
        ],
      ),
    ),
  );
}
