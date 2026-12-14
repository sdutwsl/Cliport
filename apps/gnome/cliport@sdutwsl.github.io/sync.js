import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

// No shell expansion or clipboard text in argv, the journal, or extension settings.
export function command(argv, request, cancel) {
    return new Promise((resolve, reject) => {
        const child = Gio.Subprocess.new([...argv, 'rpc'],
            Gio.SubprocessFlags.STDIN_PIPE | Gio.SubprocessFlags.STDOUT_PIPE |
            Gio.SubprocessFlags.STDERR_SILENCE);
        child.communicate_utf8_async(JSON.stringify(request), cancel, (proc, result) => {
            try {
                const [, output] = proc.communicate_utf8_finish(result);
                if (!proc.get_successful())
                    throw new Error('Cliport command declined');
                resolve(JSON.parse(output));
            } catch (error) {
                reject(error);
            }
        });
    });
}

function fingerprint(text) {
    return GLib.compute_checksum_for_string(GLib.ChecksumType.SHA256, text ?? '', -1);
}

export class ClipboardSync {
    constructor(argv, clipboard, unlocked) {
        this.argv = argv;
        this.clipboard = clipboard;
        this.unlocked = unlocked;
        this.cancel = new Gio.Cancellable();
        this.busy = false;
        this.reset();
    }

    reset() {
        this.baseline = null;
        this.revision = null;
        this.peer = null;
    }

    close() {
        this.cancel.cancel();
        this.reset();
    }

    async tick() {
        if (this.busy || this.cancel.is_cancelled())
            return;
        this.busy = true;
        const active = () => !this.cancel.is_cancelled() && this.unlocked();
        const rpc = request => command(this.argv, request, this.cancel);
        try {
            if (!active())
                return this.reset();
            const status = await rpc({op: 'status'});
            if (!active() || !status.headless || !status.text_only || status.paused ||
                !status.trusted.some(device => device.online))
                return this.reset();
            const text = await this.clipboard.read();
            if (!active())
                return this.reset();
            const digest = fingerprint(text);
            if (this.baseline === null || this.peer !== status.id) {
                // Never publish data present at startup or while disconnected.
                this.baseline = digest;
                this.revision = status.revision;
                this.peer = status.id;
                return;
            }
            if (digest !== this.baseline) {
                this.baseline = digest;
                if (text && new TextEncoder().encode(text).length <= 1024 * 1024) {
                    await rpc({op: 'send', text});
                    return;
                }
            }
            if (status.revision && status.revision !== this.revision) {
                const item = await rpc({op: 'read'});
                if (!active() || !item?.text)
                    return;
                // The selection may have changed while the subprocess was running.
                if (fingerprint(await this.clipboard.read()) !== this.baseline || !active())
                    return;
                const next = fingerprint(item.text);
                if (next !== this.baseline)
                    this.clipboard.write(item.text);
                this.baseline = next;
                this.revision = item.origin + '/' + item.clock;
            }
        } catch (_) {
            // A restart or a filtered value must not cause repeated upload attempts.
            this.reset();
        } finally {
            this.busy = false;
        }
    }
}
