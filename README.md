<!---
README.md. The README for SimpleBackup.
Copyright (C) 2025 Benjamin Cassell

This program is free software: you can redistribute it and/or modify it under
the terms of the GNU General Public License as published by the Free Software
Foundation, either version 3 of the License, or (at your option) any later
version.

This program is distributed in the hope that it will be useful, but WITHOUT ANY
WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A
PARTICULAR PURPOSE.  See the GNU General Public License for more details.

You should have received a copy of the GNU General Public License along with
this program.  If not, see <http://www.gnu.org/licenses/>.
-->

# SimpleBackup

A simple script for backing up and restoring data from named directories.

## Setup and Configuration

The features provided in this script are all plain-old Bash. Several features
use newer Bash functionalities (e.g. associative arrays and quoted variable
expansion), so Bash 4.4 or newer is recommended (4.3 is the minimum; the script
refuses to load on anything older). `rsync` must also be installed. The script
itself was created on the Windows Subsystem for Linux (WSL), although it is
intended to be used in other environments as well (e.g. your favourite Linux
distribution, your SteamDeck, Cygwin, your Macbook). I actually wrote this
script in the first place so I could easily sync offline Diablo 2: Resurrected
characters to and from my Git repository on my PC and my SteamDeck. I hope you
find some cool other uses.

Start by adding simplebackup.sh to at least one of the scripts that runs during
your shell startup (e.g. .profile, .bashrc, etc.):

```
source somepath/simplebackup.sh
```

Where `somepath` is the directory in which you have saved the script. You may
need to restart your session after making this change:

```
exec bash
```

SimpleBackup keeps its configuration files in `${HOME}/.simplebackup`. This
directory is created automatically the first time you add a key, but you can
also create it up front (this is safe to re-run, and never touches existing
keys):

```
sbup-config
```

## Adding and Removing Keys

SimpleBackup adds configuration files using keys. To create a new configuration
file with a given key, source path, and destination path, use the add command:

```
sbup-add mykey source destination
```

Key names may contain letters, digits, `.`, `_` and `-`, and may not start with
`.` or `-`. The source and destination are stored as absolute paths, so
relative paths are resolved against the directory you run `sbup-add` from, and
later commands work no matter which directory you run them in. The source and
destination may not be the same directory, or nested inside one another.

Configurations created by older versions of SimpleBackup may contain relative
paths. Saving or loading these is refused; just re-run `sbup-add` for the key
to store absolute paths (note that this resets its filters).

Further interactions with the script will use this key to adjust the
configuration, move files, etc. If the key already exists at creation time, you
will be asked to either overwrite it (deleting all previous contents) or abort.

You can remove an existing key and all of its associated configurations with
the following command:

```
sbup-remove mykey
```

You can see the contents of a particular key's configuration using the
showconfig command:

```
sbup-showconfig mykey
```

To list all configured keys along with their source and destination, run:

```
sbup-list
```

## Saving Files

To create a backup of files for a configured key, run:

```
sbup-save mykey
```

Saving is a destructive operation. Files that are not present in the source directory
will be removed from the destination directory, unless they match a filter pattern.

## Restoring Files

To restore a backup of files for a configured key, run:

```
sbup-load mykey
```

Loading is a destructive operation. Files that are not present in the
destination directory will be removed from the source directory, unless they
match a filter pattern.

## Empty Directories

If the directory being copied from has no files to copy (e.g. because a drive
isn't mounted, or because everything in it matches a filter), saving or loading
would only delete files from the other side. SimpleBackup asks for confirmation
before doing this, and aborts if it can't get an answer (e.g. when run from a
script with no input).

## Dry Runs

Both `sbup-save` and `sbup-load` accept a dry-run flag, which lists the files
that would be copied or deleted without changing anything. A dry run is a good
idea before a load, since loading overwrites your live files. The flag can go
before or after the key:

```
sbup-save -n mykey
sbup-save mykey --dry-run
sbup-load -n mykey
sbup-load mykey --dry-run
```

## Adding and Removing Filters

When saving and restoring files, SimpleBackup ignores files present in the
filters list (i.e. it will not copy files from the source, nor delete files
from the destination, if they match a pattern on the filter list). To add
filters, run:

```
sbup-addfilters mykey filter1 filter2 ...
```

To remove filters, run:

```
sbup-removefilters mykey filter1 filter2 ...
```

Filters use the same syntax pattern as exclude patterns for rsync.

