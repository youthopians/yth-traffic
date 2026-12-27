# YTH Project Management

Youthopians' internal tool for projects, tasks, reviews and team availability.

- **App:** https://youthopians.github.io/yth-traffic/
- **Hosting:** GitHub Pages (this repo, `main` branch, root folder)
- **Database and logins:** Supabase (project `ntkvbyolsbayiqbaskxx`). Data is never stored in this repo.
- **Security:** row-level security rules are in `supabase/schema.sql`. The key in `index.html` is Supabase's *publishable* key, which is designed to be public. Never commit the secret key.

To change the app, edit `index.html` and push to `main`; GitHub Pages republishes within a minute.

## Chat and phone app

- **Chat** needs `supabase/chat.sql`, run once in the Supabase SQL editor after `schema.sql`. Until then the Chat page says it isn't switched on. The same file makes the database return to team members only the tasks they are on, the projects they are part of, their retainers and their notifications; admins still read everything.
- **Private messages** can be read only by the two people in them. Admins can't open them in the app.
- **Install on a phone:** open the app link, then More > Install on this phone.
