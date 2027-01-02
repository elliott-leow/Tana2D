# Tana2D download site

[The install page](https://tana2d.vercel.app/) is a static Vercel project.
Deploy only `website/`. The macOS build runs locally. The DMG is excluded
from Git and included in the Vercel upload.

## Prepare the preview

Run the following from the repository root on a Mac with Xcode Command Line Tools.

```sh
scripts/stage-download.sh
python3 -m http.server 8080 --bind 127.0.0.1 --directory website
```

The script builds a clean export of the commit linked in `website/index.html`.
It uses ad hoc signing and a plain disk image, verifies the contents, and
prints the SHA-256 digest. It leaves the installed app and signing settings
alone. The preview is unnotarized and macOS can block it. Keep the source
download available. For a notarized release, follow the [release instructions](INSTALL.md#package-a-release)
and stage that verified artifact instead.

To update the preview, change the revision in the setup and source links
together. Update the displayed version and DMG filename in `index.html`
and `vercel.json`. Remove outdated disk images from the deployment directory.

## Publish

After checking the install dialog, source link and reset control locally,
stop the server. Run the following from the root with an authenticated Vercel CLI.

```sh
cd website
vercel link --project tana2d --scope elliott-leows-projects
vercel deploy --prod --dry
vercel deploy --prod
```

Confirm that the dry run includes one DMG and excludes local environment
files. Compare a fresh download from the public URL against the staged
file and run `scripts/verify-release.sh` on the downloaded image.

## Artwork

The icon comes from `assets/Tana2D.icns`. The orbit illustration is an
original SVG. The locally hosted photographs are [snowy peaks by @ro_ka](https://unsplash.com/photos/a-mountain-covered-in-snow-with-a-sky-background-b10Cc99gMlM)
and [a poppy by @benkupke](https://unsplash.com/photos/close-up-of-a-vibrant-orange-poppy-flower-Y3fpqj3bsQc)
from [Unsplash](https://unsplash.com/license).
