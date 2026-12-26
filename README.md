# FaceTag

A small native macOS app that finds faces in a folder of photos, groups them by person, lets you name a whole group at once, and writes
the names to `.xmp` sidecar files. Cats too. Everything runs on your Mac; nothing is uploaded.

It was made for one person's workflow and is shared as it is. It writes to files beside your photos, so try it on copies first.

## Build
You need macOS 15 or later, the Command Line Tools (Swift 6) and the face model (below).

    bash build.sh              # builds and installs ~/Applications/FaceTag.app
    bash build.sh some/folder  # builds into that folder instead
    bash test.sh

Build files go to `.build`; set `FACETAG_BUILD` to put them elsewhere.

## Face model
Put `FaceEmbedding.mlpackage` in `~/Library/Application Support/FaceTag/`. It is in `FaceEmbedding.mlpackage.tar.gz` of
[RuiSumida/AuraFace-v1-CoreML](https://huggingface.co/RuiSumida/AuraFace-v1-CoreML) on Hugging Face, SHA-256
`f0522fa717caa2ee4659465aa49ee184d00cd369839fb353173de43141b37eff`. `build.sh` copies it into the app. See `LICENSES.md`.

## Cat model (optional)
Without it, cats are still found and get boxes, but are not recognised: you name each one by hand. To have them recognised, add a
`CatEmbedding.mlpackage` to the same folder before building: a Core ML model that takes a 224 by 224 picture of a cat's face and gives
128 numbers. FaceTag was made with one converted from [NekoNet](https://github.com/tokudayo/NekoNet). The model is not included, because that
repository states no licence. The conversion steps are not included either.

## Use
1. Scan Folder. Scanning only reads the folder.
2. People: open a group, click any wrong faces to deselect them, type the name.
   Photos, Suggestions: click the faces that are right. Photos, Replaced: photos whose file was replaced since you named them.
   The menu beside the search box in Photos shows only the photos of one person.
   A photo's view also has a Keywords row: every other keyword in its .xmp file, to change, remove or add.
   Tick several groups or people (the circle, or arrow keys and Space) to Ignore or Delete them at once.
   Resting the pointer on a face shows the whole photo; the Hover switch at the bottom of the sidebar turns that off.
   Double-click a face to see its photo filling the window and go on naming there. Pinch to zoom.
   The Size slider at the bottom of the sidebar makes the thumbnails larger or smaller.
3. Removing a name, renaming, Delete Name, and a folder's Remove All Tags take names out of the .xmp files at the next write.
4. Review XMPs: see what will change in each file, edit faces there if needed, then write. Undo on a file, or Undo All, forgets what was
   going to be written. **A write itself cannot be undone.**

A write changes only the names, face boxes and keywords you changed, and what a Capture One session knows that is newer. Everything else
in an existing .xmp file is left as it is.

### Files
Every photo gets its own file: `NAME.xmp` for a raw file, or without one for the first file of that name, and `NAME.JPG.xmp` and so on
for the others. A RAW and its JPEG get the same names and stay in step.

### Capture One
FaceTag can be used on a folder before importing it, or on the folder of a session. What you entered there (stars, color tags, keywords,
title and so on) goes into the same .xmp files; where the two differ, the one saved last counts. Move photos **with their .xmp files**.
In Capture One the keyword filter shows `People > Name`. For a Smart Album use Keywords *contains* the name.
If you move a folder, right-click it in FaceTag's sidebar and choose Folder Was Moved.

## Command line
`facetag scan FOLDER [readers]`, `facetag moved OLD NEW`, `facetag status`.
The command line uses the same database as the app; set `FACETAG_DB` to use another one, for example for tests.
