// Google Apps Script: مزامنة Team Advertising مع Google Sheets كل 5 دقائق
const SUPABASE_URL = 'https://ezjuzcjzgaafvdzeexdc.supabase.co';
const SUPABASE_KEY = 'sb_publishable_Eap4kWL3E9QgqzGajAiN9g_pJCo44Ha';
const TZ = 'Africa/Cairo';

function setup() {  // شغّليها مرة واحدة بعد ضبط EMAIL و PASSWORD
  ScriptApp.getProjectTriggers().forEach(t => ScriptApp.deleteTrigger(t));
  ScriptApp.newTrigger('sync').timeBased().everyMinutes(5).create();
  sync();
}

function api_(token, path) {
  const r = UrlFetchApp.fetch(SUPABASE_URL + '/rest/v1/' + path, {
    headers: { apikey: SUPABASE_KEY, Authorization: 'Bearer ' + token }, muteHttpExceptions: true });
  if (r.getResponseCode() >= 300) throw new Error(path + ': ' + r.getContentText());
  return JSON.parse(r.getContentText());
}

function sync() {
  const props = PropertiesService.getScriptProperties();
  const login = UrlFetchApp.fetch(SUPABASE_URL + '/auth/v1/token?grant_type=password', {
    method: 'post', contentType: 'application/json', headers: { apikey: SUPABASE_KEY }, muteHttpExceptions: true,
    payload: JSON.stringify({ email: props.getProperty('EMAIL'), password: props.getProperty('PASSWORD') }) });
  const token = JSON.parse(login.getContentText()).access_token;
  if (!token) throw new Error('فشل تسجيل الدخول، راجعي EMAIL و PASSWORD في Script Properties');

  const people = api_(token, 'profiles?select=*&order=full_name');
  const name = {}; people.forEach(p => name[p.id] = p.full_name || p.email);
  const fmt = (v, f) => v ? Utilities.formatDate(new Date(v), TZ, f) : '';
  const st = { new: 'جديدة', in_progress: 'جارية', completed: 'تم', cancelled: 'ملغاة' };
  const rl = { admin: 'أدمن', manager: 'مدير', supervisor: 'مشرف', designer: 'مصمم' };

  write_('المهام', ['رقم', 'العنوان', 'المصمم', 'الحالة', 'الإنجاز %', 'الموعد', 'الأولوية', 'متأخرة', 'آخر تحديث'],
    api_(token, 'v_tasks?select=*&order=task_no.desc').map(t => [t.task_no, t.title, name[t.designer_id] || '', st[t.status] || t.status,
      t.progress, fmt(t.due_date, 'yyyy-MM-dd'), t.priority, t.is_overdue ? 'نعم' : '', fmt(t.updated_at, 'yyyy-MM-dd HH:mm')]));
  write_('الحضور', ['التاريخ', 'المصمم', 'الحضور', 'الانصراف', 'الساعات', 'التأخير (د)', 'الحالة'],
    api_(token, 'v_attendance?select=*&order=day.desc').map(a => [a.day, a.full_name, fmt(a.check_in, 'HH:mm'), fmt(a.check_out, 'HH:mm'),
      a.worked_hours, a.minutes_late, a.status]));
  write_('الفريق', ['الاسم', 'الدور', 'الوظيفة', 'الإيميل', 'نشط'],
    people.map(p => [p.full_name, rl[p.role] || p.role, p.job_title || '', p.email, p.active ? 'نعم' : 'لا']));
}

function write_(sheetName, header, rows) {
  const ss = SpreadsheetApp.getActiveSpreadsheet();
  const sh = ss.getSheetByName(sheetName) || ss.insertSheet(sheetName);
  sh.clearContents();
  sh.getRange(1, 1, 1, header.length).setValues([header]).setFontWeight('bold').setBackground('#00AEEF').setFontColor('#ffffff');
  if (rows.length) sh.getRange(2, 1, rows.length, header.length).setValues(rows);
  sh.setRightToLeft(true); sh.setFrozenRows(1);
}
