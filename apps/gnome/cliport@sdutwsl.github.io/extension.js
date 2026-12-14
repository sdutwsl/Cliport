import GLib from 'gi://GLib';
import St from 'gi://St';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {ClipboardSync} from './sync.js';

export default class CliportExtension extends Extension {
    enable() {
        const executable = GLib.find_program_in_path('cliport-daemon') ??
            GLib.find_program_in_path('cliport');
        if (!executable)
            return;
        const board = St.Clipboard.get_default();
        const selection = St.ClipboardType.CLIPBOARD;
        this._sync = new ClipboardSync([executable], {
            read: () => new Promise(resolve => {
                board.get_text(selection, (_, text) => resolve(text));
            }),
            write: text => board.set_text(selection, text),
        }, () => !Main.sessionMode.isLocked);
        this._timer = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 900, () => {
            this._sync.tick();
            return GLib.SOURCE_CONTINUE;
        });
    }

    disable() {
        if (this._timer) {
            GLib.Source.remove(this._timer);
            this._timer = null;
        }
        this._sync?.close();
        this._sync = null;
    }
}
