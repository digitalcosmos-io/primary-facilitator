# The project's website (single-page application)

The site for https://primaryfacilitator.com/: Quasar (Vue 3) + TypeScript + Vite, built as a
static single-page application. No backend, no forms, no analytics, no cookies.

It follows the maintainer's other sites: the same framework versions, the same `dc-*` design
system in `src/css/app.scss` (only the palette is this site's own), the same layout and page
structure. English only.

```bash
npm install        # dependencies (package-lock.json is the lockfile; npm only)
npm run dev        # development server
npm run check      # eslint + type check
npm run build      # production build into dist/spa
```

| Path | What |
|---|---|
| `src/config/site.ts` | name, address, menu, the maintainer credit |
| `src/layouts/MainLayout.vue` | header, mobile drawer, footer, theme switch |
| `src/pages/` | one file per page; the copy lives in the page |
| `src/css/app.scss` | the design system: tokens for light and dark, layout, type, cards, code blocks |
| `firebase.json` | hosting rules: every path answers with `index.html`, security headers |

- **Content rule**: everything on a page must be true of the repository today. The status page
  mirrors the Status section of the root `README.md`; change both together. Sample output uses
  placeholder machine names, never a real lab's.
- **Publishing**: `npm run deploy` checks, builds and publishes `dist/spa` to Firebase Hosting;
  `npm run deploy:preview` publishes to a preview channel that expires after seven days.
  `firebase.json` names only a deploy target, `website`. Which Firebase project and hosting site
  that target is lives in `.firebaserc`, which is ignored, so no account detail is tracked here.
  On a new checkout create it once: `firebase use --add`, then
  `firebase target:apply hosting website <hosting-site-id>`. Any other static host works too if
  it answers unknown paths with `index.html` (the router uses real paths).
- **The maintainer credit** in the footer is one of the few places an organisation is named
  (`CLAUDE.md`, hard rule 1).
- `site/` in the repository root is the earlier single-file version of this website.
