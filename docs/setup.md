# Put the site and Portal online

Two parts. The public site works alone, with the preview data. The Portal needs the database.

## 1. Public site

1. In the repository, open **Settings > Pages** and set **Source** to **GitHub Actions**.
2. Open **Actions > Publish site > Run workflow**.

It publishes at `https://<owner>.github.io/rya/` with a banner that says it is a preview.

## 2. Database

The hosted project is in **Sydney (ap-southeast-2)** on the Free plan. Move to Pro before any personal data beyond officials and sign-ins goes in. On 22 December 2026 it was given migrations 0100 to 1100, the three Edge Functions, 25 NSW clubs and 27 events. The example SMMC season was left out.

1. For a new project only: create it in Sydney at [supabase.com](https://supabase.com).
2. To send later changes from GitHub, open **Settings > Secrets and variables > Actions** and add:

   | Kind | Name | Where it comes from |
   |---|---|---|
   | Secret | `SUPABASE_ACCESS_TOKEN` | Supabase > Account > Access tokens |
   | Secret | `SUPABASE_DB_PASSWORD` | The password you chose for the project |
   | Variable | `SUPABASE_PROJECT_REF` | Project settings > General |

3. Then run **Actions > Update database** after each change to `supabase/`. It applies only what is new.
4. In Supabase, open **Authentication**:
   - **URL configuration**: set the Site URL to `https://<owner>.github.io/rya/portal/`, and add the same address to the redirect list.
   - **Email**: turn on confirmation, and set the shortest password to 10.
   - **Multi-factor**: turn on authenticator app (TOTP).
   - **SMTP**: Supabase's own email only reaches members of your Supabase team. Connect Resend here before inviting anyone else.
5. Add two repository variables, `SUPABASE_URL` and `SUPABASE_ANON_KEY`, from **Project settings > API keys**. Use the anon or publishable key. The build refuses a secret key.
6. Run **Publish site** again. From now on it also runs every hour.

Supabase's security report lists the ten `_public` views and the functions that signed-in people can call. Both are on purpose: the views are the only thing visitors can read, and each function checks the caller's role itself.

## 3. First system admin

Create an account in the Portal, confirm the email, then run this in the Supabase **SQL editor**:

```sql
insert into public.user_roles (auth_user_id, org_id, role)
select u.id, o.id, 'system_admin' from auth.users u, public.orgs o
where u.email = 'YOUR-EMAIL' and o.type = 'national';
```

Then turn on two-step login in **My account**. Every other role is given out in the Portal. Name a second system admin early.

**Someone lost their phone:** check who they are, then delete their factor in Supabase under **Authentication > Users**.

## 4. mySailingResults

1. Set the secrets in a terminal, never in the Portal, in chat or in this repository:

   ```sh
   npx supabase secrets set CRON_SECRET=<a long random value> MSR_API_KEY_SMMC=<the club's key>
   ```

2. In the Portal, open **Data and keys** for the club, turn on sending and enter the key name, such as `MSR_API_KEY_SMMC`.
3. Run this once in the SQL editor, so the queue is sent every 5 minutes:

   ```sql
   create extension if not exists pg_net;
   select vault.create_secret('<the same CRON_SECRET>', 'cron_secret');
   select cron.schedule('msr-push', '*/5 * * * *', $$
     select net.http_post(url := 'https://<project-ref>.supabase.co/functions/v1/msr-push',
       headers := jsonb_build_object('x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret')))
   $$);
   ```

## 5. Backups

Free has no restorable backups. Until Pro, save a copy each week to a private place:

```sh
npx supabase db dump --data-only -f rya-data.sql
```

Do not save it in this repository or as a GitHub Actions artifact. Both are public.

The hourly site build reads the database, which also stops a Free project from pausing.
