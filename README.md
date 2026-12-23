# Bubulle

A year of predictions between friends, an AI and a goldfish that always says 50.

- The website is this folder: plain files, no build step. GitHub Pages serves it.
- `config.js` holds the address of the database (Supabase). Both values are public by design; the rules in `db/schema.sql` protect the data.
- `db/schema.sql` is the whole database; `db/functions/join` is the only server code (it turns an invitation into an account).
- Never put a secret key, a name or a private question in this repository: it is public.
