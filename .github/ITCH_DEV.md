# itch.io development builds

The verified nightly workflow can upload its four archives to a separate
itch.io project. The upload is disabled by default. It never modifies the
public YouTD2 project's channels or enables GitHub releases.

## Setup

1. Create `praytic/youtd2-dev` as a draft or restricted itch.io project. Do not
   make the development project public. If testers need access, use the
   restricted project's access controls. Confirm ownership and visibility
   before enabling the workflow.
2. In repository Settings, create an Actions environment named `itch-dev`.
   Restrict deployments to the main branch and set the environment
   variable `ITCH_DEV_TARGET` to `praytic/youtd2-dev`.
3. Store the dedicated Butler credential as a version of the Google Cloud
   Secret Manager secret `youtd2-itch-dev-butler-api-key` in project
   `youtd2` (project number `341799487928`). Use the console or pipe the
   value directly into `gcloud secrets versions add` with
   `--project=youtd2 --data-file=-`. Keep the key out of GitHub settings,
   chat and logs.
4. Set the repository Actions variable `YOUTD2_ITCH_DEV_UPLOADS` to `true`
   only when the target is verified private or restricted. This flag is
   independent of `YOUTD2_NIGHTLY_RELEASES`.
5. After the first successful upload, verify all four hidden channels in
   the private project's edit page. If using browser play, mark the
   web channel as playable in the HTML project. Reveal files only to the
   intended testers, not the public.

## Authentication

The `itch_dev` job uses GitHub OIDC and direct Workload Identity Federation.
The provider `projects/341799487928/locations/global/workloadIdentityPools/youtd2-itch-dev/providers/github`
must be provisioned in the dedicated `youtd2` project and check the
repository and owner IDs,
main branch, schedule event, GitHub-hosted runner, environment and both
workflow paths. Keep the provider condition in sync when renaming workflows.
Grant the federated identity Secret Accessor only on the development secret.
Only the upload step receives the latest key as `BUTLER_API_KEY`. A missing
or disabled latest version stops publication.

## Publication

The schedule uses main, requires the full verification suite and PlaytestBot
replay, and verifies each archive's SHA-256 and CRC before any upload.
All four development channels use a code-and-archive version identifier.
Butler is pinned and checksum-verified. Unchanged files are not re-uploaded.
Authenticated channel status is checked before uploading any archive.
The hidden flag is used only to create a new channel; existing channels
retain their visibility, so the separate project must remain restricted.
A failed push stops the later pushes; completed channels are not rolled back.

Manual validation-only runs still do not stage or upload packages. To halt
development uploads, set `YOUTD2_ITCH_DEV_UPLOADS` to `false`.

- [Butler installation](https://itch.io/docs/butler/installing.html)
- [Butler authentication](https://itch.io/docs/butler/login.html)
- [itch.io project access controls](https://itch.io/docs/creators/access-control)
