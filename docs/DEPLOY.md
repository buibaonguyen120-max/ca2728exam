# Deploy (Netlify from GitHub)
1. Put `index.html` at the repo root, branch `main`. Netlify project: no build command, publish directory `/`.
2. Supabase → Authentication → URL Configuration: Site URL + Redirect URLs = the Netlify (or custom) domain.
3. Run SQL files in `sql/` in order in the Supabase SQL Editor (safe to re-run).
4. Optional: Project configuration → General → turn off "Powered by Netlify badge".
5. Custom domain: Netlify Domain management → add domain → follow DNS steps; add it to Supabase URLs too.
