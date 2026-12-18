# getpulsewire.com

This is the static marketing site for Pulsewire. It uses the same `PRIVACY.md` as the iPhone app and contains fictional sample readings only.

## Local development

From the repository root, run the following commands with Bun and Portless installed.

```sh
cd website
portless run --name web.pulsewire bun run dev
```

Run `portless get web.pulsewire` for the local URL. Stop the server with `Ctrl-C`. After editing files, run `bun run build` in `website/` and refresh the page.

## Build and test

The site has no package dependencies. The first build downloads four sample screens and a silent video from this repository’s public attachments. Each build checks their SHA-256 digests, including files already in `.cache/`. To build and test in `website/`, run the following commands.

```sh
bun run build
bun test
```

## Publishing

Run `bun run build` from `website/` with the repository root available for `PRIVACY.md`. Publish only the contents of `website/dist/`. The canonical URLs and sitemap expect HTTPS on `getpulsewire.com`. Check the domain, DNS and certificate before linking the public site. Invitation requests use email while TestFlight is private.

Use a host that supports `_headers` or copy its rules into the host configuration. Verify `/privacy/`, the custom 404 page and byte-range playback of `/assets/tour.mp4`. The site loads its own fonts and media and has no analytics or tracking scripts.
