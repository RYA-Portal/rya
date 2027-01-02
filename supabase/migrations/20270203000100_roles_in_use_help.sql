-- The help page for Committee and roles, now that every role in use is listed with or without a person (John, 2 Jan).
-- Design: registers-and-updates.md s13.

update public.help_articles set body_md = replace(replace(replace(body_md,
  '- **In use**: take the tick away', '- **In use** means you have this role. It is then listed under **Committee** or **Other roles**, with or without a person. Take the tick away'),
  'Press **Add a person**, or **Fill this role** beside a vacant one, and choose the name from your list of members. Their email and phone number are filled in. Tick every role they have.', 'Press **Add a person**, and tick every role they have. To fill one vacant role, press **Fill this role** beside it. Choose the name from your list of members. Their email and phone number are filled in.'),
  'and a committee role with a position open shows as vacant.', 'and a role with a position open shows as vacant.') where slug = 'contacts-committee';
