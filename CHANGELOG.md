# Changelog
## 0.29.2 - 28 Dec 2026
- Face boxes of upside-down photos written by 0.14.2 or older now get the mark that LightCraft needs: Review XMPs lists the file as
  "face boxes only". Only where a face FaceTag found itself confirms how the boxes are meant; boxes drawn by hand alone stay as they are.
- The counts in the sidebar, the People list and an opened group are faster in a large library (database version 16).
- Review XMPs checks several photos at once, much faster on a NAS. A JPEG that has to be looked into is no longer read whole.
- Split Off on a named person's page: takes the name off the selected faces and puts them in a group of their own (two undo steps).
- Naming is faster in a large library, a scan no longer holds the catalog locked while it reads the drive, and stars given while an
  .xmp file is being written are kept for the next write.

## 0.29.1 - 27 Dec 2026
- Much faster reading of new photos in a large library with many names still to be written: only the names of the photo just read and
  its pair are looked at, and only faces that changed are saved after grouping.
## 0.29.0 - 27 Dec 2026
- A group, a person, Likely and Ignored can show Headshots or the Full Photo each face is in, with the face marked. The choice is kept.
## 0.28.0 - 26 Dec 2026
- Click a folder in the sidebar to see every photo in it, with the face boxes and names drawn on them. Filter by With faces, To name, Named or
  No faces, search, and click a photo or a box to open it. Each folder has a progress bar.
- When a scan or a write finishes, a notification appears at the top right instead of a report window. Click it to read the report.
- Scanning a folder again now removes photos whose files are gone, with their faces and tags, as Synchronize does in LightCraft.
  A file moved inside the folder keeps its names.
- Faces from photos that were moved or deleted are no longer shown in groups, suggestions or Ignored, or counted for a person.
## 0.27.0 - 26 Dec 2026
- Review XMPs: a file whose face boxes were made for a picture of another shape now asks how to add the name. Keep Them, Add Mine (for the way
  Lightroom marks portrait photos), Replace Them, or Names Only. It can be done for all such files at once, and changed until you write.
## 0.26.2 - 26 Dec 2026
- Tooltips on the buttons and boxes of questions, the search box, keyword menus and the other places that had none.
- The Hover switch no longer hides tooltips. It still turns off the large preview and choosing a face by pointing.
## 0.26.1 - 26 Dec 2026
- A Back button at the top left of a photo filling the window returns to the page you came from.
## 0.26.0 - 26 Dec 2026
- A Size slider at the bottom of the sidebar makes the face and photo thumbnails larger or smaller, on every page.
## 0.25.0 - 26 Dec 2026
- Double-click a face in People, or in an opened group or person, to see its photo filling the window. Naming, Ignore, Delete Tag, drawing a box
  and the arrow keys work there as in the preview. A single click works as before (in People it now waits for a possible second one).
- The preview has a button to fill the window and back, and a double-click on the photo does the same. Pinch to zoom, two fingers to move; Esc closes.
## 0.24.0 - 26 Dec 2026
- People: the arrow keys show where they are with an orange frame, and Space selects or deselects that group or person.
  With Hover off, the arrow keys move the frame without opening the large preview.
## 0.23.0 - 26 Dec 2026
- A Hover switch at the bottom of the sidebar. Off: resting the pointer on a face or photo shows no large preview or tooltip and chooses no face.
## 0.22.0 - 26 Dec 2026
- People: named people have a selection circle too. The bar at the bottom has Ignore and Delete for everything selected.
  Delete takes names away (their faces become unnamed) and deletes the faces of selected groups. Ignore hides all the faces. Command-Z undoes it in one step.
## 0.21.0 - 26 Dec 2026
- Review XMPs has the same photo editor as the Photos page. Click a row to edit it.
- Undo on a file, and Undo All, forget what was going to be written: names, keywords and stars go back to what the file says. Command-Z reverses it.
- A name renamed or deleted in FaceTag is no longer copied back from a Capture One session saved later.
## 0.20.2 - 26 Dec 2026
- Review XMPs is faster: raw files are no longer searched from end to end. The list fills while the files are checked.
## 0.20.1 - 26 Dec 2026
- People shows only names that have photos in the folders in the list, also for names without a face box.
- The Delete Name question is one line, without counts and folder names.
## 0.20.0 - 26 Dec 2026
- Delete Name (right-click a person in People, or the button on their page) takes a name off every photo, in every folder, and out of the list.
  Its faces become unnamed again. The .xmp files lose the name at the next write of their folder. Command-Z brings it back.
## 0.19.1 - 26 Dec 2026
- A name you renamed or removed is no longer put back by a Capture One session that still holds it as a keyword. Before, the write was refused
  ("unrelated metadata would have changed") or, if it was the file's only keyword, the old name was written beside the new one.
## 0.19.0 - 25 Dec 2026
- A photo's view has a Keywords row with every keyword its .xmp file has, apart from the names shown on the photo. Change or remove one, or add
  one; it is written at the next write, to a RAW and its JPEG alike.
- Face boxes another program made can be renamed, moved, resized and removed. Before, a moved box was written as a second box, a box whose name
  is not a keyword was not shown, and a box holding other details was refused. Those details now go on to the new box.
- A keyword you removed is no longer copied back from a Capture One session, unless the session saves that photo again. An .xmp file that is
  newer than the session keeps its own keyword list, also one that holds names only.
## 0.18.2 - 25 Dec 2026
- A face you named in FaceTag that the .xmp file calls something else is no longer a conflict: the name given in FaceTag is written, and the
  other name leaves the file, unless that person is elsewhere in the photo. A box holding details from another program is still left alone.
## 0.18.1 - 25 Dec 2026
- A RAW and its JPEG (same folder, same name) keep the same names: a name added to or taken off one in FaceTag is done to the other.
## 0.18.0 - 25 Dec 2026
- No history. FaceTag no longer keeps a record of what it wrote to each file, or copies of the files from before. Every run reads the .xmp
  files as they are now. It only keeps the names you added or removed and have not written yet.
- Writing can no longer be undone. Undo of naming (Command-Z) is as before.
- Removing a name, renaming and Remove All Tags still take the name out of the .xmp files at the next write.
## 0.17.0 - 25 Dec 2026
- A name deleted in another program stays deleted: if a name's keyword was in the .xmp file when FaceTag last read or wrote it and is not there
  any more, the name is taken off the photo in FaceTag too. The next write also removes the face box and the rest FaceTag had put there for it.
  The face stays, unnamed. So load metadata in the other app before working in a folder there, or it may save over names it never read.
## 0.16.1 - 25 Dec 2026
- A write is refused, and asks for a new preview, if Capture One saved the photo again in between and that changes which of the two is newer.
## 0.16.0 - 25 Dec 2026
- Where a Capture One session and the .xmp file say different things, the one saved last counts: stars, color tag, title and the other fields,
  and keywords. What the newer .xmp file does not have at all is still taken from the session. Before, what was entered in Capture One always won.
- The dates are those of the files, so any later change in either app makes its file the newer one, also a change to something else.
- Undo gives an .xmp file its old date back.
## 0.15.0 - 25 Dec 2026
- Every photo has its own .xmp file, named as LightCraft names it. A raw file, or without one the first file by name, has NAME.xmp; each other
  file of that name has its whole file name, such as NAME.JPG.xmp. A RAW and its JPEG are no longer refused as sharing a sidecar: both are written.
- A photo nobody was named on takes the names of the other photo of the same name, with the face boxes if both have the same shape. Once a photo
  has names or decisions of its own, it keeps to those.
- A new .xmp file takes over the keywords, people and face boxes stored inside the photo; an existing one takes over only face boxes, and only
  if it has none. Without this, LightCraft no longer sees those in the photo once there is a sidecar.
- Face boxes of upside-down photos say which way they are meant, so that LightCraft puts them on the faces.
## 0.14.2 - 25 Dec 2026
- Cats: "Max", "Milo" and "Max or Milo" no longer silence each other. FaceTag suggests "Max or Milo", and one of the two alone only when
  each has 20 examples and one is clearly closer. On 549 named cat faces, each compared with other shoots only: 34 without a suggestion before, 8 now.

## 0.14.1 - 25 Dec 2026
- Remove All Names is now Remove All Tags and gives a clean slate: ignored and deleted faces become unnamed faces again too, and "Not this
  person", splits and merges are forgotten. Boxes drawn by hand and then ignored or deleted are gone. Stars stay. Command-Z brings everything back.

## 0.14.0 - 25 Dec 2026
- Remove All Names, in a folder's menu and in Review XMPs: takes every name off the photos of that folder, after a question. The faces stay and
  are grouped again, so they can be named afresh. Stars, ignored and deleted faces and other folders do not change. Names already in .xmp files
  leave them at the next write. A later scan does not bring the old names back. Command-Z undoes it until FaceTag is closed.
- Photos: choose a person beside the search box to see only the photos in which that person is named. It works together with the other filters.

## 0.13.3 - 24 Dec 2026
- The arrow keys work on every page: Review XMPs and Reports go through their list; People, opened groups and people, Suggestions and Ignored
  go from face to face and show the preview of each, so it can be named or rated at once. In Photos without anyone, Return opens the photo.
  Command-1 to 4 changes the page.

## 0.13.2 - 24 Dec 2026
- Photos: the arrow keys go from photo to photo whatever was clicked last. Until now they did nothing there while the sidebar still had the
  keyboard. While a name or a search is being typed, they move the cursor as usual.

## 0.13.1 - 24 Dec 2026
- The page Write Names is now called Review XMPs, in the sidebar, the title and the Go menu. It works as before.

## 0.13.0 - 24 Dec 2026
- Names can be written while a scan is still running. Write Names shows its list during a scan, and writing has its own progress and Cancel.
  Faces found or named later can be written again. A scan knows the files FaceTag has just written, so it never turns a newer name back.

## 0.12.0 - 24 Dec 2026
- Stars: press 1 to 5 to rate a photo, 0 to clear, in Photos (also for several selected photos), an opened photo, every preview and Write
  Names. In People's Photos without anyone, point at the photo. It works while an empty name box has the cursor; once something is typed,
  digits are text. Command-Z undoes it.
- Photos that have stars show them, wherever they were given: FaceTag, a Capture One session, the .xmp file or the camera.
- Stars go into the .xmp files with Write Names. The last change counts: stars changed later in Capture One or in the file are not replaced.

## 0.11.0 - 24 Dec 2026
- People shows everything that is still open: groups, then single faces that match no other unnamed face (no longer behind Show), and at the
  end the photos where no face was found and nobody is named. Click one to draw a box or add who is there. Both parts can be hidden.
- Write Names: a name can be taken off a photo right in the preview, with the cross on its box or the button below the photo. The list is
  worked out again and goes on to the next file. Command-Z puts it back. A name that was written already leaves the file at the next write.
- Command-Z works right away. Until now it could do nothing until the Edit menu had been opened once.

## 0.10.0 - 24 Dec 2026
- The .xmp files now say who is in a photo. Every scan reads the names and face boxes in them, also those from another program, another Mac
  or an earlier FaceTag database, so nobody is asked about again. If a file was changed elsewhere, the file counts; a name changed in
  FaceTag and not written yet stays. A name that disappears from a file is not removed in FaceTag. Scanning still only reads.
- Names travel with a photo that is moved or renamed together with its .xmp file. A renamed photo without one is recognised by its size and
  time, if no other photo could be meant.
- Suggestions: after the last face of a person, the next person in the list opens, not the first, and the preview goes on there too.
- At a face, Tab completes the name being typed, or fills in the first suggestion if the box is empty. It no longer leaves the box.

## 0.9.9 - 24 Dec 2026
- Faces that were named, ignored or deleted in another folder are no longer shown again when the photo was already known in this folder too.
  Until now that only worked for photos that were new to FaceTag. Decisions made in this folder are never changed by it.
- After the last unnamed face in a photo gets its name, the Photos page goes on to the next photo, as it did after Ignore and Delete Tag.
- The same in People: after a name, Ignore or Delete Tag in the preview, the preview of the next unnamed group or face opens. After the last
  faces of an opened group are named or ignored, the next group opens.
- A name can be typed right at the face, in Photos and in the preview. The cursor is there already, and with an empty box the arrow keys
  still go from photo to photo. The second click of a double click no longer names or ignores the face that comes next.

## 0.9.8 - 24 Dec 2026
- A scan now searches photos without a face thoroughly by itself, once per photo, so Rescan for Faces is no longer needed for that. It does
  this last: the other photos can be named meanwhile. Photos scanned with an earlier version are searched at the next scan of their folder.

## 0.9.7 - 24 Dec 2026
- Rescan for Faces no longer gives up on a photo without a visible face. It looks again in a much brighter version of the raw file, and if
  that shows no face either, it puts a box around the head of a person seen from behind, from the side or as an outline, to name by hand.

## 0.9.6 - 24 Dec 2026
- Write Names no longer asks whether the photos are already in Capture One: they are always tagged before the import. The question before
  writing has a reminder instead: for photos in a catalog, choose Sync Metadata there first, so stars are not lost.
- Removed the option for a NEF and a JPEG with the same name. If there is such a pair, FaceTag still notices
  it and leaves it alone.

## 0.9.5 - 24 Dec 2026
- Rescan for Faces finds more faces that are small, dark or turned away. In 24 photos of one person where a scan found nobody, it now finds
  someone in 19 instead of 13. The normal scan is unchanged.

## 0.9.4 - 24 Dec 2026
- A photo you have tagged before is recognised when its folder was renamed, or when it was moved or copied: same file name, size and time.
  Names, ignored and deleted faces, and hand-drawn boxes come along, so you do not have to tag it again. Its picture is still compared.

## 0.9.3 - 24 Dec 2026
- The version number is always shown at the bottom left of the window.

## 0.9.2 - 23 Dec 2026
- A collage, a mirror or a picture in a picture can show one person several times. Naming someone twice in a photo is now a question, with
  the photo shown, instead of an error. For a group you can skip just those faces and name all the others. Asked once per photo and name.

## 0.9.1 - 23 Dec 2026 (not installed separately)
- A name with "or" in it, such as Max or Milo, stands for two who look alike, so it can be in one photo twice (A or B or C: three times).
  Any other name stays at once per photo.

## 0.9.0 - 23 Dec 2026
- Cats: FaceTag finds and recognises them, from the separate pets trial. They are named like people, but never compared with them. A cat
  whose face cannot be seen gets a box to name by hand.
- Cats are written as the keywords Name and Pets|Name, with a box of type Pet, and not as a person shown. A name written under People before
  moves to Pets at the next write.
- The next scan of a folder reads all its photos once more to look for cats. Names, ignored faces and boxes stay.
- Limits: only cats, not dogs. Other animals and toys are sometimes taken for a cat; ignore those faces. Two cats that look much alike can
  be mixed up.

## 0.8.21 - 23 Dec 2026 (not installed separately)
- Much less memory. Going quickly through 100 photos, 15 panoramas among them, took up to 4.2 GB; now up to 1.3 GB the first time and 0.8 GB
  after that. A scan of the same folder took up to 3.3 GB; now 1.3 GB. The faces found are the same.
- Panoramas (DNG) are opened one at a time, with less memory. FaceTag keeps small copies of the last 200 in ~/Library/Caches/FaceTag on this
  Mac, never beside the photos.
- Photos are read a few at a time, never twice, and not at all if you have already moved on. The scan reads 4 photos at once instead of 8.
- Pictures kept for speed have a limit in megabytes. They are dropped when the Mac runs short, or after half a minute in another app.

## 0.8.20 - 23 Dec 2026
- The warning about moved photos has two buttons, at the top and in the sidebar. Remind Me Later hides it until FaceTag is opened again.
  Acknowledge removes it for good. Either way it comes back if more photos move.

## 0.8.19 - 23 Dec 2026
- The full path of each folder is shown in the sidebar, on every page, and under the folder in Write Names.
- The preview in Write Names lists what the .xmp says in plain words: people, stars, keywords, creator and so on. Changes are green, older
  values crossed out. The exact file is under Show raw file.

## 0.8.18 - 23 Dec 2026
- When photos were moved or deleted outside FaceTag, a warning says how many, and FaceTag goes on with the photos that are still there. It
  looks at the start, when you come back to its window and before every write preview. A photo that is put back is there again, with its names.
- A drive that is not connected is not taken for moved photos.

## 0.8.17 - 23 Dec 2026
- Capture One is only part of it if a session was used on the folder: otherwise FaceTag writes names only, as before, and Write Names does
  not mention sessions.

## 0.8.16 - 23 Dec 2026
- Everything a Capture One session keeps about a photo goes into the .xmp: stars, color tag, keywords, title, description, headline, creator
  and contact details, copyright, usage terms, location, categories, job and Getty fields. Before, only missing stars did.
- What you entered in Capture One replaces an older value in the .xmp. What Capture One only read from the photo fills gaps. A field you
  cleared is taken out if the .xmp still has exactly the value you cleared. The preview lists all of it. Keywords are only added.
- Photos without names get an .xmp too if you entered something for them in Capture One.
- For photos already in Capture One, FaceTag now says Sync Metadata instead of Load Metadata, which can bring back old stars.

## 0.8.15 - 23 Dec 2026
- Stars given in a Capture One session go into the .xmp together with the names. Capture One sets a photo to 0 stars when it loads an
  .xmp without a rating, so an .xmp with names only could erase them. Write Names also offers to add the stars to files written before.
- A rating that is already in an .xmp is never changed. If the stars cannot be read, or change after the preview, that file is not written.
  Capture One's own files are only read. Stars kept in a catalog are not seen.

## 0.8.14 - 23 Dec 2026
- The full path of the photo is shown above it, under the file name. It can be selected and copied.

## 0.8.13 - 23 Dec 2026
- The large photo also shows a small chosen face enlarged in a corner, like the hover preview.

## 0.8.12 - 23 Dec 2026
- A face is chosen the moment the pointer is on it, without the short wait of 0.8.11.
- After Ignore or Delete Tag the next unnamed face to the right in the same photo is chosen, then the ones left of it. Only when none is
  left does Photos go on to the next photo, now after Ignore too.

## 0.8.11 - 23 Dec 2026
- Resting the pointer on a face chooses it, without a click, in the large photo and in the hover preview. Passing over a face on the way
  to a button does not, and nothing changes while a name is being typed or a box is being drawn. Clicking still works.

## 0.8.10 - 23 Dec 2026
- In Photos, Delete Tag opens the next photo when no face in this one still needs a name. If one does, it is chosen and the photo stays.

## 0.8.9 - 23 Dec 2026
- Resting the pointer on a photo shows its metadata: date taken, camera and lens, exposure, size, location, title, rating and keywords, and
  the keywords in its .xmp file. In Photos, Open Photo, Write Names and the hover preview, where date, camera and exposure are also always
  visible under the photo. Photos and .xmp files are only read for this.

## 0.8.8 - 23 Dec 2026
- Delete Tag for a box that is wrong: right-click the box or its name, or click the red cross on the chosen box. In the hover preview,
  Photos and Open Photo, and with a right-click on any face in a list. The box and its name go, also from the .xmp file at the next
  write, and a rescan does not bring them back. Command-Z does.

## 0.8.7 - 23 Dec 2026
- Every button, link, menu item, photo and face now says what it is and what a click does when the pointer rests on it. Photos show their
  file name, who is in them and what is left to do. Buttons inside macOS question boxes cannot show this.

## 0.8.6 - 23 Dec 2026
- Review is now part of Photos. Its lists are two more filters there: Suggestions (faces that look like someone you have named) and
  Ignored. They appear only while there is something in them, and the search works in them too. The number beside Photos in the sidebar is
  how many suggestions wait. Command-2 is Photos, Command-3 Write Names, Command-4 Reports.

## 0.8.5 - 23 Dec 2026
- Write Names no longer reports a conflict for FaceTag's own .xmp files when a folder was added again, or through the folder around it, and
  people were renamed since. A file counts as FaceTag's own only if its content is exactly what FaceTag wrote. People who are in the file
  but not named yet in the new folder stay in it.

## 0.8.4 - 23 Dec 2026
- Ignore is now also beside the chosen unnamed face, at its upper right, away from the likely names. In the preview, Photos and Open Photo.

## 0.8.3 - 23 Dec 2026
- Changing the name of a named face asks whether to change only this face or all faces of that person. In the preview, Photos and
  Open Photo.
- Rename a person with a right-click in People. As before, a name you already have joins the two people, and Command-Z undoes it.

## 0.8.2 - 23 Dec 2026
- New Photos page: small pictures of all photos with who is in them, and the chosen photo large beside them. Name faces there, click a
  likely name under a face, drag a box around a missed one. Arrow keys go from photo to photo; Command- or Shift-click selects several.
- New filters with counts: All, To name, Named, No faces. Replaced and Not read appear only when there are such photos. "No faces" no
  longer includes photos that were not read yet. Search finds file names and people.

## 0.8.1 - 23 Dec 2026
- Every face drawn or resized by hand is logged, to improve face finding later: an untouched copy of the photo, the box, the name, the
  other faces, and whether the normal and the thorough scan find that face. Later changes and undo are logged too. It is in "Manual Tags"
  beside the database (File, Show Manual Tag Log), stays on this Mac, and is kept when a folder is removed.
- Reports shows how much space the copies take and can delete them. The log itself stays.

## 0.8.0 - 23 Dec 2026
- People, Review, Photos and the folder counts fill in while a scan is running, and faces can be named during it.
- Groups keep their number when faces are grouped again. A name given in the preview goes only to the faces that were in the group when
  the preview opened. Anything decided while faces are being grouped is kept.
- In the preview, likely names are also right under the chosen face: click one to use it. Other unnamed faces show the best guess with a
  question mark.
- Add a missed face in the hover preview: drag a box around it and type the name. Before, this was only possible in Open Photo.
- Rescan for Faces: a slower, more thorough look at the full-size photo in overlapping parts. For one photo in the preview and in
  Open Photo, for the selected photos in Photos, and for a folder in its "..." menu (Rescan for Missed Faces). Named, ignored and
  hand-drawn faces stay. It also finds more false or blurred faces, which can be ignored.
- Command line: `facetag again FOLDER`.

## 0.7.1 - 23 Dec 2026
Fixes for every open finding of the safety reviews of 0.3.0 and 0.4.0.
- Names are never written beside a photo that changed and has not been read since, or could not be read. This is checked in the
  preview and again just before each file is written.
- A photo replaced by another one of the same size and time, as when a burst is renumbered, is now noticed on APFS and HFS+ drives.
- When a photo was replaced and its .xmp file still has the old names, FaceTag says so in the scan report, in Write Names and in the photo.
- After a crash in the middle of replacing a sidecar, an empty or cut-off file another program had just saved is put back, not deleted.
- Remove Folder and Start Blank keep every decision: also "not this person", split and merged groups, and boxes drawn by hand.
- Remove Folder and Start Blank say so first if an interrupted write must be finished, since that can change .xmp files.
- Start Blank removes all folders or none.
- More faces found in phone photos: they were read from a small embedded thumbnail. JPEG, HEIC, PNG and TIFF photos are read once more at
  the next scan. Names stay; some boxes become more exact, so Write Names may list files with "face boxes only".
- Reading an unchanged photo again never holds back its names. Database version 6; older databases are upgraded when opened.

## 0.7.0 - 23 Dec 2026
- New look after Capture One: its own dark greys, and its orange for what is chosen. In photos, the chosen face is orange, named
  faces are green and unnamed ones light grey. Warnings are yellow.
- Fixed: after ignoring the last unnamed face in a photo, the button turned into Restore Face, so another click brought the face
  back. The preview now closes when nobody in the photo is left to name. Ignored faces are labelled in it.
- People shows only photos from the folders in the list: covers, counts and the faces of each person. "From earlier folders" is gone.
  People from removed folders are still recognised, and their names are still offered when you type.

## 0.6.2 - 23 Dec 2026
- Ignore Face in the preview and in the right-click menu of unnamed faces and groups. Ignored faces are in Review, Ignored, where
  they can be restored; Command-Z also brings them back.

## 0.6.1 - 23 Dec 2026
- Fixed: a completed name could not be typed over in the preview. The rest of a known name is now shown in grey; Tab or the right
  arrow accepts it, and Return uses exactly what was typed.

## 0.6.0 - 23 Dec 2026
- Name people in the preview: type and press Return, or click a likely name. Every face in the photo is marked; click another one
  to name it too. The preview stays while the pointer is in it or a name is being typed; Escape closes it. On a group in People,
  the name goes to the whole group.
- Name boxes complete names you already have while you type. Return uses the name, Delete drops the completed part.
- Write Names lists every .xmp file to create or update by itself. Point at one to see its photo, the names and the exact file.
- Fixed: some unnamed faces were left blank in People when their group had the same number as a named person.

## 0.5.0 - 23 Dec 2026
- Rest the pointer on a face to see the whole photo, large, with that face marked. A small face is also shown enlarged.

## 0.4.0 - 23 Dec 2026
- Remove Folder, in the "..." menu beside each folder. It changes no photo or sidecar. Named and ignored faces are kept, so people
  are still recognised and nothing decided is lost if the folder is scanned again. Unnamed faces are dropped, and earlier steps can
  no longer be undone with Command-Z. Written sidecars can still be undone from Reports after scanning the folder again.
- People from removed folders are under "From earlier folders" in People.
- At launch FaceTag asks whether to continue with the earlier folders (finishing a scan that was cut short) or start blank.
- Point at a running scan, or at the folder being scanned, to see the latest log lines.
- Command line: `facetag remove FOLDER`. Database version 4; 0.3.0 databases are upgraded when opened.

## 0.3.0 - 23 Dec 2026
Fixes from the independent safety review.
- App icon (drawn by `icon.swift`).
- Recovery removes a half-written sidecar only if the journal shows FaceTag created that very file.
- Undo is journaled: interrupted at any point, it finishes or can be run again. No staging files are left.
- An outside edit made in the last moment before a write or undo wins. On drives without rename-exchange (exFAT, many NAS
  shares) a very short gap remains for updates.
- Metadata from other programs inside the keyword and face-box properties is kept, and the final check covers it.
- If another program changed a sidecar, nothing in it counts as FaceTag's. An old name still there is a conflict.
- Person and face numbers are never reused; a failed undo stays available; joining people keeps "not this person" answers.
- Review starts with nothing ticked, and a refresh never ticks a face. Shift-click follows faces, not positions.
- A preview belongs to its folder. Photos are checked against the scan before each write.
- A different photo under an old file name holds back the old names (Photos, Replaced) until you decide.
- Export refuses links and files that are not reports. Reports now compare every other file in the folder before and after.
- Hand-drawn and resized boxes use only the face inside them. One person cannot be named twice in a photo.
- Only one FaceTag at a time can scan, write or recover with the same database.
## 0.2.0 - 23 Dec 2026
- App window: people, groups, review, photos, write names, reports.
- XMP sidecar writing with preview, conflict checks, backup, verification, undo and crash recovery.
- Mirror-averaged face matching. Group splits and merges stay as set.
- Suggestions refresh after naming. Minimum similarity raised from 0.42 to 0.46.
- New sidecars work on drives without exclusive rename (exFAT; SMB is expected to use the same path but is untested).
## 0.1.0 - 23 Dec 2026
- Scanner, database, grouping and command line.
