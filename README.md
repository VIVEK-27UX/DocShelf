# DocShelf

DocShelf is a native SwiftUI file manager for iPhone and iPad. LinQ inspired the preview-led collections, filter chips, and collection-scoped search. DocShelf uses preview cards for collections in Files.

## Run in Xcode

Open DocShelf.xcodeproj, select the DocShelf scheme, choose an iOS simulator, and click Run. For a physical device, configure the same Apple development team and App Group for DocShelf and DocShelfShare under Signing & Capabilities. If your team uses a different bundle or App Group identifier, update the target settings, both entitlements, and the matching source constants.

## Import and organize

- Home shows your folders and all files across the library. File-type filters sit beside the Files heading. Recents lists files by when you opened or added them.

- Create nested collections in Files. Use Remove from Smart Collection to remove a reference while keeping the stored file. Collections open in grid view. Use the toolbar’s Show Tree action to browse the expandable tree. Use Move Up One Level in the item menu to move it to its parent collection.
- Drag a file from Apple Files onto the collection screen. DocShelf opens its normal import sheet with the current collection or Smart Collection selected. On iPhone, start the drag, switch apps while holding the file, then release over the collection screen.
- Automatic file-type tags such as PDF, Word, and Keynote appear in the import sheet and file filters. Open Filters using the sliders button beside the Files heading. Use the switches to choose which document, presentation, spreadsheet, and archive filters can appear in your file list.

- To move an original from Apple Files, tap **+ → Import Files** in DocShelf, select one or more originals, and choose one destination for the batch. DocShelf uses the same destination and summary screens as the share extension. If the provider denies the move but grants lasting read access, DocShelf adds a link and leaves the original at its source.
- From WhatsApp, Drive, or another app, tap **Share → DocShelf** and choose a destination. **Import** saves the attachment to DocShelf’s shared inbox and closes the share sheet. DocShelf automatically places it in the selected collection the next time it runs. The source app keeps its original. When sharing from Apple Files, turn on **Move Original from Files** to select and verify the originals together in DocShelf before moving them to the destination already chosen.
- Files stored by DocShelf appear in **Files → On My iPhone → DocShelf** with the default storage location.
- Collections in Files are storage destinations. Smart Collections reference files and can share a single copy. When import finds an identical unlocked file, Keep a Separate Copy saves another file at a destination you choose. Create a Virtual View lets you pick a regular collection or create a nested one. The view appears in DocShelf alongside stored files and opens the single stored original. Storage → Duplicates reviews identical copies already stored in different locations.
- Touch and hold a file or collection for its actions. Drag it onto a collection to move it, or hold over a collection to open it during a drag. Move is also available through the item menu.
- Search the library or the current collection or Smart Collection. Content indexing covers PDF text (up to 50 pages), the beginning of plain text files, and OCR for images. Automatic categories come from file type. For generic filenames, DocShelf uses extracted text to suggest a name when available.
- Set a local reminder in the import sheet. Recently Deleted shows the time left before permanent deletion and supports restore. DocShelf clears expired items when the app opens or returns to the foreground after the 30-day retention period.

## Manage Storage

Use the Storage tab to review the largest stored files, files that haven’t been opened in DocShelf for 90 days, and identical stored copies. Virtual views and externally linked files use the space of their originals and are excluded. Duplicate removal uses Recently Deleted, which is also available in the Storage tab.

## Share and protect

- Select multiple items, then use Share → Share as Collection to offer a directory to the system share sheet, or Share as ZIP to send one portable archive that unpacks into a folder. AirDrop availability depends on the device and the offered item.
- Compress File exports a single Zlib-compressed file. Create ZIP packages files and folders into a ZIP archive. Compression and ZIP exports are limited to approximately 128 MiB in this version.
- Password Protect encrypts the file with AES-GCM and a key derived from the password. DocShelf needs the same password to preview it later. The protected file remains encrypted when shared and can be opened in DocShelf while its library entry is intact.

## Settings

Use the gear on Home to choose System, Light, or Dark appearance. Enable Triple Tap to Import to open the Files picker by tapping the screen three times while browsing in DocShelf. The Import to DocShelf action is also available in the Shortcuts app.
