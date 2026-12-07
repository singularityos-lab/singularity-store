namespace Singularity.Apps.Store {

    public class SxiClient : Object {
        private const string BUS_NAME = "dev.sinty.SXI1";
        private const string OBJECT_PATH = "/dev/sinty/SXI1";

        private DBusProxy? proxy = null;
        private HashTable<string, Singularity.BackgroundWork> followed = new HashTable<string, Singularity.BackgroundWork> (str_hash, str_equal);

        public signal void changed ();
        public signal void progress (string app_id, string stage, int64 done, int64 total);
        public signal void finished (string app_id, string error);

        public bool available {
            get { return proxy != null && proxy.g_name_owner != null; }
        }

        public async void open () {
            var bus = Environment.get_variable ("SXI_BUS") == "session" ? BusType.SESSION : BusType.SYSTEM;
            try {
                proxy = yield new DBusProxy.for_bus (bus, DBusProxyFlags.DO_NOT_LOAD_PROPERTIES,
                    null, BUS_NAME, OBJECT_PATH, BUS_NAME, null);
                proxy.g_signal.connect (on_signal);
                proxy.notify["g-name-owner"].connect (() => changed ());
            } catch (Error e) {
                proxy = null;
                debug ("SXI daemon unavailable: %s", e.message);
            }
        }

        private void on_signal (string? sender, string name, Variant parameters) {
            switch (name) {
                case "Changed":
                    changed ();
                    break;
                case "Progress":
                    string id, stage;
                    int64 done, total;
                    parameters.get ("(ssxx)", out id, out stage, out done, out total);
                    progress (id, stage, done, total);
                    break;
                case "Finished":
                    string id, error;
                    parameters.get ("(ss)", out id, out error);
                    unfollow (id);
                    finished (id, error);
                    break;
            }
        }

        private async Json.Array? list (string method) {
            if (!available) return null;
            try {
                var reply = yield proxy.call (method, null, DBusCallFlags.NONE, -1, null);
                string data;
                reply.get ("(s)", out data);
                var parser = new Json.Parser ();
                parser.load_from_data (data);
                var root = parser.get_root ();
                if (root == null || root.get_node_type () != Json.NodeType.ARRAY) return new Json.Array ();
                return root.get_array ();
            } catch (Error e) {
                warning ("SXI %s: %s", method, e.message);
                return null;
            }
        }

        public async Json.Array? list_available () {
            return yield list ("ListAvailable");
        }

        public async Json.Array? list_installed () {
            return yield list ("ListInstalled");
        }

        public async void refresh () throws Error {
            if (!available) return;
            yield proxy.call ("Refresh", null, DBusCallFlags.NONE, 180000, null);
        }

        public void follow (string app_id, Gtk.Widget bar) {
            unfollow (app_id);
            var work = Singularity.BackgroundWork.observe ();
            followed[app_id] = work;
            work.notify["foreground"].connect (() => {
                if (proxy == null) return;
                proxy.call.begin ("Follow", new Variant ("(sb)", app_id, work.foreground), DBusCallFlags.NONE, -1, null);
            });
            work.follow (bar);
        }

        private void unfollow (string app_id) {
            var work = followed[app_id];
            if (work == null) return;
            followed.remove (app_id);
            work.finish ();
        }

        public async void install (string app_id) throws Error {
            yield proxy.call ("Install", new Variant ("(s)", app_id), DBusCallFlags.NONE, -1, null);
        }

        public async void remove (string app_id) throws Error {
            yield proxy.call ("Remove", new Variant ("(s)", app_id), DBusCallFlags.NONE, -1, null);
        }

        private static string? _system_build = null;

        public static string system_build () {
            if (_system_build == null) {
                string? build = Environment.get_os_info ("BUILD_ID");
                _system_build = build != null && valid_build (build) ? build : "";
            }
            return _system_build;
        }

        public static bool valid_build (string build) {
            if (build.length != 6 || build[2] != 'A') return false;
            for (int i = 0; i < 6; i++) {
                if (i != 2 && !build[i].isdigit ()) return false;
            }
            return true;
        }

        public static bool runs_here (Json.Object release) {
            string need = release.get_string_member_with_default ("min_os", "");
            string have = system_build ();
            if (need == "" || have == "") return true;
            return strcmp (have, need) >= 0;
        }

        private static int64 installed_sequence (Json.Object app, out string arch) {
            arch = "";
            if (!app.has_member ("installed") || !app.has_member ("releases")) return 0;
            var installed = app.get_object_member ("installed");
            if (installed == null) return 0;
            string slot = installed.get_string_member_with_default ("slot", "");
            var releases = app.get_array_member ("releases");
            for (uint i = 0; i < releases.get_length (); i++) {
                var r = releases.get_object_element (i);
                if (r.get_string_member_with_default ("slot", "") == slot) arch = r.get_string_member_with_default ("arch", "");
            }
            return installed.get_int_member_with_default ("sequence", 0);
        }

        public static bool has_update (Json.Object app) {
            if (!app.has_member ("installed") || !app.has_member ("releases")) return false;
            string arch;
            int64 current = installed_sequence (app, out arch);
            var releases = app.get_array_member ("releases");
            for (uint i = 0; i < releases.get_length (); i++) {
                var r = releases.get_object_element (i);
                if (arch != "" && r.get_string_member_with_default ("arch", "") != arch) continue;
                if (!runs_here (r)) continue;
                if (r.get_int_member_with_default ("sequence", 0) > current) return true;
            }
            return false;
        }

        public static string needs_system (Json.Object app, out string version) {
            version = "";
            if (!app.has_member ("releases")) return "";
            string arch;
            int64 current = installed_sequence (app, out arch);
            if (arch == "") arch = native_arch ();
            var releases = app.get_array_member ("releases");
            Json.Object? newest = null;
            for (uint i = 0; i < releases.get_length (); i++) {
                var r = releases.get_object_element (i);
                if (r.get_string_member_with_default ("arch", "") != arch) continue;
                if (newest == null || r.get_int_member_with_default ("sequence", 0) > newest.get_int_member_with_default ("sequence", 0)) newest = r;
            }
            if (newest == null || newest.get_int_member_with_default ("sequence", 0) <= current || runs_here (newest)) return "";
            version = newest.get_string_member_with_default ("version", "");
            return newest.get_string_member_with_default ("min_os", "");
        }

        public static bool installable (Json.Object app) {
            if (!app.has_member ("releases")) return false;
            string arch = native_arch ();
            var releases = app.get_array_member ("releases");
            for (uint i = 0; i < releases.get_length (); i++) {
                var r = releases.get_object_element (i);
                if (r.get_string_member_with_default ("arch", "") == arch && runs_here (r)) return true;
            }
            return false;
        }

        public static string native_arch () {
            string machine = Posix.utsname ().machine;
            if (machine == "aarch64" || machine == "arm64") return "arm64";
            return "amd64";
        }

        public static void open_system_updates () {
            try {
                Singularity.Shell.ShellService shell = Bus.get_proxy_sync (BusType.SESSION, "dev.sinty.desktop", "/dev/sinty/Shell");
                shell.open_settings ("updates");
            } catch (Error e) {
                warning ("Failed to open system updates: %s", e.message);
            }
        }

        public static string[] update_ids (Json.Array? available) {
            string[] ids = {};
            if (available == null) return ids;
            for (uint i = 0; i < available.get_length (); i++) {
                var node = available.get_element (i);
                if (node.get_node_type () != Json.NodeType.OBJECT) continue;
                var app = node.get_object ();
                if (has_update (app)) ids += app.get_string_member_with_default ("id", "");
            }
            return ids;
        }
    }
}
