# The website: kvmate.s7i.dev

A home page (`/`, also the App Store support page), how to set up AMT (`/setup`), an article about AMT for people who may
never install the app (`/built-in-kvm`) and the privacy policy (`/privacy`). No scripts and no trackers: the
header in `public/_headers` blocks both. It's online. To publish a change (S7I Labs only): `npm ci`,
then `npx wrangler deploy`, in this folder.

`pages/` has the pages, `features/` the parts of the home page and `../policy/` the points of the policy. When the app
changes what it saves or sends, change `../policy/` in the same commit, and the date in `pages/privacy.html`.

    kit/site preview          # look at it on this Mac
    kit/site check            # links, contrast, tags, the policy's date
    kit/site images           # draw og.png and the touch icon again

`public/screens/` has pictures of the app with a real server and three example names in the list, in light and dark: `just store-pictures`.

`public/setup/` has the AMT menu for the setup guide, drawn by `site/draw-setup` with the same words as on a real HP
computer. `hp-options.svg` is drawn by `site/draw-hp`, measured from `metadata/real/hp-options.jpeg`. App/HelpView.swift has the same steps, so change both.

`public/jobs/` has the four drawings under "What you can do with it". `on.svg` copies the menu in App/PowerMenu.swift, so change
both. The other three are typical screens, not pictures of a real one.

`public/more/` has the drawings under "More features". The words in `find.svg`, `copy.svg`, `hardware.svg` and `display.svg` come
from the app; the computers are examples.

`public/disk-image.svg` is drawn from Alpine Linux starting on a real HP. Its bar copies App/DriveBar.swift, so change both.
