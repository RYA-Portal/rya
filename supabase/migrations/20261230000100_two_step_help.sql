-- Say where the two-step login code comes from: people waited for a message that is never sent.
-- replace() leaves the article alone if someone has rewritten these steps in Portal > Help.
update public.help_articles set body_md = replace(body_md,
$old$1. Install an authenticator app on your phone.
2. In the Portal, open **My account** and scan the code.
3. Type the 6-digit number the app shows.
$old$,
$new$1. Install an authenticator app on your phone, such as Google Authenticator or Microsoft Authenticator.
2. In the Portal, open **My account**, choose **Set up two-step login** and scan the QR code with the app.
3. Type the 6-digit number the app shows.

Keep the app. When you sign in again, open it, find **RYA Portal** and type the number it shows. The Portal does not send the number by email, text or notification.

If you lose the phone or the app, a system admin can reset two-step login after checking who you are. Add a second device in **My account** as a spare.
$new$)
where slug = 'two-step-login';
