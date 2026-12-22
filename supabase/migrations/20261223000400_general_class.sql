-- A class for races that mix boats, such as SMMC's General Handicap.
-- It has no row in msr_class_map yet, so its events stay out of mySailingResults until they give it a class number.
insert into public.classes (code, name, slug, sort) values ('GEN', 'General', 'general', 90);

update public.help_articles set body_md = replace(body_md, 'DF95, RCL or SOL.', 'DF95, RCL, SOL or GEN (General, for mixed fleets).')
where body_md like '%DF95, RCL or SOL.%';
