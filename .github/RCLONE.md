# Setup rclone

Rclone is an advanced way to sync assets between your computer and google drive.

Note that if you're using the public version of assets (assets_public), you can ignore this page and manually download files from drive.

## Setup steps

1. Install rclone from [here](https://rclone.org/downloads/).
2. Go to this [page](https://console.cloud.google.com/apis/credentials/oauthclient/909699965518-qt5c21qf6r7mr3rg26vkh6nml4s397e7.apps.googleusercontent.com?project=youtd2-385722). Copy and save `client_id` and `client_secret` to a text file. You will need them in the next step.
3. Follow the instructions [here](https://rclone.org/drive/) to configure `rcloud`. When prompted for `client_id` and `client_secret`, use the strings you have copied in the previous step.
4. Check that the remote is installed correctly. This command will print the installed `<remote>`.
```
rclone listremotes
```
5. This command should print the list of folders insides assets in Google Drive.
```
rclone lsd <remote>:assets
```
6. Transfer files to your local.
```
rclone sync -P --filter-from rclone-filter "<remote>:assets" "assets"
```

Now you should be able to run the project inside the Godot editor. If you make changes to a file inside assets folder, make sure to update Google Drive as well. There are two options.

**First option - Google Drive upload.**

1. Upload a file to [Google Drive](https://drive.google.com/drive/u/1/folders/1V9GN1uoX9-mu2J5IoWPaNJU2aC_ejGIA)
2. Run `rclone sync`
3. Generate `.import` by opening the file in the editor
4. Commit `.import` file to remote

**Second option - rclone copy.**
1. Move a file to `assets` folder
2. Generate `.import` by opening the file in the editor
3. Commit `.import` file to remote
4. Upload the file to <remote>.
```
rclone copy -v --filter-from rclone-filter assets <remote>:assets
```

## Restore nightly access

If **Fetch client assets** reports `invalid_grant`, renew the Google authorization
for the repository secret. A working Drive browser session does not renew it.
Use a computer with a browser, rclone, and GitHub CLI signed in as a maintainer
who can update Actions secrets. Choose the YouTD2 assets account in Google.

Run this in Bash. It creates a temporary config with only the `gdrive` remote.
The Google scope allows reading the account's Drive. The root folder sets
the starting path to YouTD2. Use a dedicated account with access to the assets.
The download check must succeed before the secret is replaced.

```bash
(
  set -eu
  umask 077
  dir=$(mktemp -d)
  trap 'rm -rf "$dir"' EXIT
  cfg="$dir/rclone.conf"
  rclone --config "$cfg" config create gdrive drive scope drive.readonly \
    root_folder_id 1pioECTTyM3sdxBRNxUUV_EH2gsFvZY4v >/dev/null
  rclone --config "$cfg" cat gdrive:assets/misc/icob_min.png --count 1 >/dev/null
  gh secret set RCLONE_GDRIVE_CONF --repo Praytic/youtd2 < "$cfg"
)
```

Keep the config out of logs, issues and commits. In Actions, rerun the failed
jobs of the latest scheduled **Verify** run on main. Check the asset download
and full match. A regular push or manual Verify run skips the nightly job.
