# getpulsewire.com

This is the static marketing site for Pulsewire. It uses the same `PRIVACY.md` as the iPhone app and contains fictional sample readings only.

## Local development

```sh
bun install --frozen-lockfile
portless run --name web.pulsewire bun run dev
```

The local URL is printed by Portless. The dev process is in `website/` and stops with `Ctrl-C`.

Build and test the static output with:

```sh
bun run build
bun test
```

The build verifies checksums for the sample screens and tour before copying them into `dist/`. The `dist/` directory is generated and ignored. It can be published to a static host with `getpulsewire.com` added after DNS and domain setup are complete.

The site has no analytics or tracking scripts. `_headers` provides a restrictive content security policy, no-referrer policy and permissions policy for static hosting.
