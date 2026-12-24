# The website: kvmate.s7i.dev

A home page (`/`, also the App Store support page) and the privacy policy (`/privacy`). No scripts and no trackers: the
header in `public/_headers` blocks both. **It isn't online yet.** Publishing it is the owner's decision.

`pages/` has the two pages, `features/` the parts of the home page and `../policy/` the points of the policy. When the app
changes what it saves or sends, change `../policy/` in the same commit, and the date in `pages/privacy.html`.

    kit/site preview          # look at it on this Mac
    kit/site check            # links, contrast, tags, the policy's date
    kit/site images           # draw og.png and the touch icon again

`public/screens/` has pictures of the app with the owner's real server, in light and dark: `just store-pictures`.
