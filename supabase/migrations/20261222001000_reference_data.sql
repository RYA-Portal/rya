-- Data every environment needs: roles, who may grant them, ARYA, states, classes, templates.

insert into public.roles (code, level, label, mfa_required, sort) values
  ('system_admin','national','System admin',true,10),
  ('arya_admin','national','ARYA admin',true,20),
  ('arya_events','national','ARYA events',false,30),
  ('state_admin','state','State admin',true,40),
  ('registrar','state','State registrar',true,50),
  ('results_approver','state','Results approver',true,60),
  ('regatta_officer','state','State regatta officer',false,70),
  ('state_results_officer','state','State results officer',false,80),
  ('class_registrar','class','Class registrar',true,90),
  ('club_admin','club','Club admin',false,100),
  ('membership_secretary','club','Membership secretary',false,110),
  ('treasurer','club','Treasurer',false,120),
  ('race_officer','club','Race officer',false,130),
  ('results_officer','club','Results officer',false,140),
  ('judge','any','Judge',false,150),
  ('viewer','any','Viewer',false,160);

-- levels-matrix.md s2. The system admin can grant anything.
insert into public.role_grants (granting_role, grantable_role, scope) select 'system_admin', code, 'any' from public.roles;
insert into public.role_grants (granting_role, grantable_role, scope) values
  ('arya_admin','arya_events','own_org'), ('arya_admin','viewer','own_org'), ('arya_admin','state_admin','any'), ('arya_admin','class_registrar','any'),
  ('state_admin','state_admin','own_org'), ('state_admin','registrar','own_org'), ('state_admin','results_approver','own_org'), ('state_admin','regatta_officer','own_org'),
  ('state_admin','state_results_officer','own_org'), ('state_admin','judge','own_org'), ('state_admin','viewer','own_org'), ('state_admin','club_admin','first_club_admin'),
  ('club_admin','club_admin','own_org'), ('club_admin','membership_secretary','own_org'), ('club_admin','treasurer','own_org'), ('club_admin','race_officer','own_org'),
  ('club_admin','results_officer','own_org'), ('club_admin','judge','own_org'), ('club_admin','viewer','own_org'),
  ('class_registrar','class_registrar','own_org'), ('class_registrar','viewer','own_org');

insert into public.app_settings (key, value, note) values ('email_mode', '"log"', 'log = write emails to the Portal email log only. send = hand them to Resend (not built yet).');

insert into public.orgs (type, name, short_name, slug, status, website_url) values
  ('national','Australian Radio Yachting Association','ARYA','arya','active','https://radiosailing.org.au');

-- Pilot states. Others are added the same way when they join.
do $$
declare v_root uuid := (select id from public.orgs where type = 'national'); r record; v uuid; s uuid;
begin
  for r in select * from (values ('New South Wales','NSW','nsw','Australia/Sydney'), ('Western Australia','WA','wa','Australia/Perth')) x(name, code, slug, tz) loop
    v := gen_random_uuid();
    insert into public.orgs (id, type, name, short_name, slug, state_id, parent_id, region_code, time_zone, status)
    values (v, 'state', r.name, r.code, r.slug, v, v_root, r.code, r.tz, 'active');
    insert into public.seasons (org_id, label, start_date, end_date) values (v, '2026-27', '2026-07-01', '2027-06-30');
    insert into public.state_calendar_settings (org_id) values (v);
  end loop;
  insert into public.seasons (org_id, label, start_date, end_date) values (v_root, '2026-27', '2026-07-01', '2027-06-30');
end $$;

insert into public.classes (code, name, slug, sort) values
  ('IOM','International One Metre','iom',10), ('10R','Ten Rater','10r',20), ('A','A Class','a',30), ('RM','Marblehead','rm',40),
  ('DF65','DragonFlite 65','df65',50), ('DF95','DragonFlite 95','df95',60), ('RCL','RC Laser','rcl',70), ('SOL','Soling','sol',80);

-- Class and event type ids supplied by mySailingResults; the same for every club.
insert into public.msr_class_map (class_id, msr_code, msr_class_id)
select k.id, k.code, m.id from (values ('IOM',1),('10R',2),('A',3),('RM',4),('DF65',8),('RCL',9),('DF95',10),('SOL',11)) m(code, id) join public.classes k on k.code = m.code;
insert into public.msr_event_type_map values ('scratch',false,1), ('handicap',false,5), ('none',false,10), ('handicap',true,11), ('scratch',true,12);

insert into public.approval_processes values ('NEW_CLUB','New club','state');
insert into public.approval_steps values ('NEW_CLUB',1,'state','state_admin');

insert into public.email_templates (code, subject, body) values
  ('ROLE_GRANTED','You now have access to {{org}}','You have been given the role "{{role}}" for {{org}} in the RYA Portal. Sign in with this email address to use it.'),
  ('NEW_CLUB_SUBMITTED','New club application: {{club}}','{{club}} has applied to join. Open Portal > Approvals to decide.'),
  ('NEW_CLUB_DECISION','Your application for {{club}}','The application for {{club}} was {{decision}}. {{note}}'),
  ('CLUB_FROM_MSR','New club from mySailingResults: {{club}}','{{club}} was added by mySailingResults. Open Portal > Clubs to invite its first club admin.'),
  ('SCHEDULE_PUBLISHED','{{org}} published {{schedule}}','{{org}} has published {{schedule}} with {{count}} events.'),
  ('EVENT_CHANGED','Changed: {{event}}','{{event}} ({{host}}) has changed. It is on {{dates}}.'),
  ('EVENT_WITHDRAWN','Cancelled: {{event}}','{{event}} ({{host}}), planned for {{dates}}, has been cancelled.'),
  ('EVENT_POSTPONED','Postponed: {{event}}','{{event}} ({{host}}), planned for {{dates}}, has been postponed. A new date is not set yet.'),
  ('EVENT_RESCHEDULE_REQUEST','New date requested: {{event}}','{{host}} has asked to move {{event}} from {{dates}}. {{note}} Open Portal > Approvals to decide.'),
  ('EVENT_RESCHEDULE_DECISION','New date for {{event}}: decision','{{note}} {{event}} is on {{dates}}.'),
  ('TICKET_NEW','[{{ref}}] {{subject}}','A support ticket is waiting for you: {{subject}}. Open Portal > Support.'),
  ('TICKET_REPLY','[{{ref}}] New reply','There is a new reply to "{{subject}}". Open Portal > Support.'),
  ('ACCESS_REQUEST','{{email}} asks to be a club admin of {{club}}','{{email}} has asked for club admin access to {{club}}. Open Portal > Access to approve or block it.'),
  ('ACCESS_COOLING_OFF','{{email}} will become a club admin of {{club}}','{{email}} will get club admin access to {{club}} in 72 hours. If this is wrong, open Portal > Access and block it.'),
  ('MSR_KEY_REJECTED','mySailingResults rejected the key for {{club}}','Events for {{club}} are not being sent to mySailingResults. Replace the key, then save the mySailingResults settings again.');
