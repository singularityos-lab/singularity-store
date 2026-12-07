using Sit;
using Gdk;
using Pango;
using Singularity;
using Singularity.Widgets;

namespace Singularity.Apps.Store {

    public class StoreApp : Singularity.Application, Singularity.Migration.Migratable, Singularity.Startup.Bootable {

        // Window
        private StoreWindow main_window;
        private WebCatalog web_catalog;
        private Box web_box;
        private Json.Array? discover_hits = null;
        private Stack main_stack;
        private Sit.Revealer? sidebar_revealer = null;
        private Sit.Button? sidebar_active_btn = null;
        private Sit.SearchEntry gtk_search_entry;
        private Button back_button;

        // HTTP
        private Soup.Session http_session;

        // Settings
        private GLib.Settings? store_settings;

        // State
        private uint search_timeout_id = 0;
        private string current_nav = "discover";
        private bool discover_loaded = false;
        private bool discover_settled = true;
        private bool installed_settled = true;
        private bool web_settled = true;
        private bool collection_started = false;
        private const int SETTLE_MS = 15000;
        private bool charts_loaded = false;
        private bool recent_loaded = false;
        private string[] installed_app_ids = {};
        private bool installed_load_then_discover = false;
        private string[] pending_update_ids = {};
        private SimpleAction update_all_action;
        private string current_search_query = "";
        private string current_detail_app_id = "";
        private string? startup_view = null;
        private string? startup_query = null;

        // Discover widgets
        private Spinner discover_spinner;
        private Widget discover_skeleton;
        private ScrolledWindow discover_scroll;
        private Box discover_box;

        // Charts widgets
        private Spinner charts_spinner;
        private ScrolledWindow charts_scroll;
        private Box charts_box;

        // Recently Updated widgets
        private Spinner recent_spinner;
        private ScrolledWindow recent_scroll;
        private Box recent_box;

        // Search / category-browse widgets
        private Spinner search_spinner;
        private StatusPage search_status;
        private Button search_status_button;
        private string current_category = "";
        private Gee.HashMap<string, Sit.Button> category_buttons = new Gee.HashMap<string, Sit.Button> ();
        private bool search_status_clears = false;
        private ScrolledWindow search_scroll;
        private Box search_result_box;

        // Installed widgets
        private Label installed_status;
        private ScrolledWindow installed_scroll;
        private WelcomePage installed_empty;
        private Box installed_box;

        // Updates widgets
        private Label updates_status;
        private ScrolledWindow updates_scroll;
        private WelcomePage updates_done;
        private Box updates_box;

        // Detail widgets
        private ScrolledWindow detail_scroll;
        private Box detail_box;
        private Expander install_log_expander;
        private TextView install_log_text;

        private SxiClient sxi = new SxiClient ();
        private WelcomeDialog? welcome = null;
        private Gee.HashMap<string, Json.Object> sxi_apps = new Gee.HashMap<string, Json.Object> ();
        private Gee.HashMap<string, AppInfo> source_apps = new Gee.HashMap<string, AppInfo> ();
        private string sources_key = "";
        private bool sources_busy = false;
        private Gee.HashMap<string, Json.Object> sxi_installed = new Gee.HashMap<string, Json.Object> ();
        private Gee.HashMap<string, Button> sxi_buttons = new Gee.HashMap<string, Button> ();
        private Button collection_btn;
        private Spinner collection_spinner;
        private ScrolledWindow collection_scroll;
        private Box collection_box;
        private bool collection_refreshing = false;
        private int64 collection_refreshed_at = 0;

        // ============================================================
        // Lifecycle
        // ============================================================

        public StoreApp () {
            Object (application_id: "dev.sinty.store", flags: ApplicationFlags.HANDLES_OPEN);
            add_main_option ("updates", 0, OptionFlags.NONE, OptionArg.NONE, _("Show available updates"), null);
            add_main_option ("installed", 0, OptionFlags.NONE, OptionArg.NONE, _("Show installed apps"), null);
            add_main_option ("plugins", 0, OptionFlags.NONE, OptionArg.NONE, _("Show plugins for your apps"), null);
            add_main_option ("search", 0, OptionFlags.NONE, OptionArg.STRING, _("Search the catalog"), _("QUERY"));
            var search_action = new SimpleAction ("search", VariantType.STRING);
            search_action.activate.connect ((v) => open_search (v.get_string ()));
            add_action (search_action);
        }

        protected override int handle_local_options (GLib.VariantDict options) {
            string? view = null;
            string? query = null;
            options.lookup ("search", "s", out query);
            if (query != null && query.strip () != "") {
                try {
                    register ();
                } catch (Error e) {
                    return 1;
                }
                if (!get_is_remote ()) {
                    startup_query = query;
                    return -1;
                }
                activate_action ("search", new GLib.Variant.string (query));
                return 0;
            }
            if (options.contains ("updates")) view = "show-updates";
            else if (options.contains ("installed")) view = "show-installed";
            else if (options.contains ("plugins")) view = "show-plugins";
            if (view == null) return -1;
            try {
                register ();
            } catch (Error e) {
                warning ("Store registration error: %s", e.message);
                return 1;
            }
            if (!get_is_remote ()) {
                startup_view = view;
                return -1;
            }
            activate ();
            activate_action (view, null);
            return 0;
        }

        private void open_files (File[] files) {
            string? id = null;
            foreach (var file in files) {
                id = Singularity.AppLinks.store_page_id (file.get_uri ());
                if (id != null) break;
            }
            if (id != null) open_app_page (id);
            else show_window ();
        }

        public void open_app_page (string app_id) {
            show_window ();
            gtk_search_entry.text = "";
            show_app_detail (app_id);
        }

        public void open_search (string query) {
            show_window ();
            gtk_search_entry.text = query;
        }

        protected override void startup () {
            base.startup ();
            http_session = new Soup.Session ();
            // Shorter timeout so the "Could not connect to Flathub" screen
            // appears promptly when the API is unreachable/down, instead of the
            // window sitting blank for half a minute.
            http_session.timeout = 12;
            load_settings ();
            setup_styles ();
            setup_menu ();
            ensure_flathub_remote ();
            ensure_update_checker ();
        }

        private File update_checker_autostart () {
            return File.new_for_path (Path.build_filename (
                Environment.get_user_config_dir (), "autostart", "dev.sinty.store.updates.desktop"));
        }

        private void ensure_update_checker () {
            var autostart = update_checker_autostart ();
            if (store_settings != null && !store_settings.get_boolean ("update-check-added")) {
                var entry = new KeyFile ();
                entry.set_string ("Desktop Entry", "Type", "Application");
                entry.set_string ("Desktop Entry", "Name", _("App Update Check"));
                entry.set_string ("Desktop Entry", "Comment", _("Shows the number of app updates on the Store icon"));
                entry.set_string ("Desktop Entry", "Icon", "dev.sinty.store");
                entry.set_string ("Desktop Entry", "Exec", "singularity-store-updates");
                try {
                    DirUtils.create_with_parents (autostart.get_parent ().get_path (), 0755);
                    entry.save_to_file (autostart.get_path ());
                    store_settings.set_boolean ("update-check-added", true);
                } catch (Error e) {
                    warning ("Update check autostart error: %s", e.message);
                }
            }
            if (autostart.query_exists ()) wake_update_checker ();
        }

        private void wake_update_checker () {
            var connection = get_dbus_connection ();
            if (connection == null) return;
            connection.call.begin ("dev.sinty.store.Updates", "/dev/sinty/store/Updates",
                "org.freedesktop.Application", "Activate",
                new GLib.Variant ("(@a{sv})", new GLib.Variant.array (VariantType.VARDICT.element (), {})),
                null, DBusCallFlags.NONE, 5000, null, (obj, res) => {
                    try {
                        connection.call.end (res);
                    } catch (Error e) {
                        debug ("Update checker not available: %s", e.message);
                    }
                });
        }

        // Flathub is a per-user remote by default; add it once so installs work on a
        // fresh account without root. Idempotent (--if-not-exists), non-blocking.
        private void ensure_flathub_remote () {
            ensure_flathub_remote_async.begin ();
        }

        private async void ensure_flathub_remote_async () {
            try {
                yield Singularity.Async.run<bool> ((c) => PackageTool.cpak (), Singularity.Async.Qos.UTILITY);
            } catch (Error e) {
            }
            PackageTool.ensure_remote ();
        }

        private void setup_menu () {
            var menu = new GLib.Menu ();
            var file = new GLib.Menu ();
            var f1 = new GLib.Menu ();
            f1.append (_("Update All Apps"), "app.update-all");
            file.append_section (null, f1);
            var f2 = new GLib.Menu ();
            f2.append (_("Close Window"), "win.close");
            f2.append (_("Quit"), "app.quit");
            file.append_section (null, f2);
            menu.append_submenu (_("File"), file);
            var edit = new GLib.Menu ();
            var e1 = new GLib.Menu ();
            e1.append (_("Find"), "app.find");
            edit.append_section (null, e1);
            var e2 = new GLib.Menu ();
            e2.append (_("Settings"), "app.settings");
            edit.append_section (null, e2);
            menu.append_submenu (_("Edit"), edit);
            var view = new GLib.Menu ();
            var v1 = new GLib.Menu ();
            v1.append (_("Featured"), "app.show-featured");
            v1.append (_("Popular"), "app.show-popular");
            v1.append (_("Recently Updated"), "app.show-recent");
            view.append_section (null, v1);
            var v2 = new GLib.Menu ();
            v2.append (_("Installed"), "app.show-installed");
            v2.append (_("Updates"), "app.show-updates");
            view.append_section (null, v2);
            var v3 = new GLib.Menu ();
            v3.append (_("Back"), "app.back");
            v3.append (_("Toggle Sidebar"), "app.toggle-sidebar");
            view.append_section (null, v3);
            menu.append_submenu (_("View"), view);
            set_menubar (menu);
            var settings_action = new SimpleAction ("settings", null);
            settings_action.activate.connect (() => {
                try {
                    Singularity.Shell.ShellService shell = Bus.get_proxy_sync (BusType.SESSION, "dev.sinty.desktop", "/dev/sinty/Shell");
                    shell.open_app_settings ("dev.sinty.store");
                } catch (Error e) {
                    warning ("Failed to open settings: %s", e.message);
                }
            });
            add_action (settings_action);
            update_all_action = new SimpleAction ("update-all", null);
            update_all_action.set_enabled (false);
            update_all_action.activate.connect (on_update_all_clicked);
            add_action (update_all_action);
            set_accels_for_action ("app.find", { "<Control>f" });
            set_accels_for_action ("app.settings", { "<Control>comma" });
            set_accels_for_action ("app.back", { "<Alt>Left" });
            set_accels_for_action ("app.toggle-sidebar", { "F9" });
            set_accels_for_action ("win.close", { "<Control>w" });
        }

        private void add_nav_action (string name, Sit.Button btn) {
            var action = new SimpleAction (name, null);
            action.activate.connect (() => btn.clicked ());
            add_action (action);
        }

        private void load_settings () {
            try {
                var source = SettingsSchemaSource.get_default ();
                if (source != null && source.lookup ("dev.sinty.store", true) != null) {
                    store_settings = new GLib.Settings ("dev.sinty.store");
                } else {
                    try {
                        string exe_path = FileUtils.read_link ("/proc/self/exe");
                        var data_dir = File.new_for_path (exe_path).get_parent ().get_child ("data");
                        if (data_dir.query_exists ()) {
                            var cs = new SettingsSchemaSource.from_directory (data_dir.get_path (), source, true);
                            var schema = cs.lookup ("dev.sinty.store", true);
                            if (schema != null) {
                                store_settings = new GLib.Settings.full (schema, null, null);
                            }
                        }
                    } catch (Error e2) {
                        warning ("Could not load store schemas from build dir: %s", e2.message);
                    }
                }
            } catch (Error e) {
                warning ("Settings init error: %s", e.message);
            }
        }

        public GLib.Variant save_model () {
            return new VariantDict ().end ();
        }

        public async void restore_model (GLib.Variant model) throws Error {
        }

        public string window_kind (Sit.Window w) {
            if (w is StoreWindow) return "store";
            if (w is WelcomeDialog) return "welcome";
            return "";
        }

        public GLib.Variant save_window (Sit.Window w) {
            var d = new VariantDict ();
            if (w is WelcomeDialog) {
                d.insert_value ("page", new GLib.Variant.int32 (((WelcomeDialog) w).page));
                return d.end ();
            }
            d.insert_value ("nav", new GLib.Variant.string (current_nav));
            d.insert_value ("view", new GLib.Variant.string (main_stack.visible_child_name ?? ""));
            d.insert_value ("app", new GLib.Variant.string (current_detail_app_id));
            d.insert_value ("category", new GLib.Variant.string (current_category));
            d.insert_value ("query", new GLib.Variant.string (current_search_query));
            return d.end ();
        }

        public async Sit.Window? rebuild_window (string kind, GLib.Variant data) throws Error {
            if (kind == "welcome") {
                if (main_window == null) return null;
                if (welcome != null) welcome.destroy ();
                open_welcome ();
                var page = new VariantDict (data).lookup_value ("page", VariantType.INT32);
                if (page != null) welcome.page = page.get_int32 ();
                var shown = welcome;
                int64 deadline = GLib.get_monotonic_time () + SETTLE_MS * 1000;
                while (shown.pending > 0 && GLib.get_monotonic_time () < deadline) {
                    GLib.Timeout.add (40, rebuild_window.callback);
                    yield;
                }
                return shown;
            }
            if (kind != "store") return null;
            if (welcome != null) welcome.destroy ();
            welcome = null;
            if (main_window != null) main_window.destroy ();
            main_window = null;
            show_window ();
            var d = new VariantDict (data);
            string nav = d.lookup_value ("nav", VariantType.STRING).get_string ();
            string action = "show-" + (nav == "discover" ? "featured" : nav == "charts" ? "popular" : nav);
            if (nav != "discover" && lookup_action (action) != null) activate_action (action, null);
            string view = d.lookup_value ("view", VariantType.STRING).get_string ();
            string category = d.lookup_value ("category", VariantType.STRING).get_string ();
            string query = d.lookup_value ("query", VariantType.STRING).get_string ();
            if (view == "detail") {
                show_app_detail (d.lookup_value ("app", VariantType.STRING).get_string ());
            } else if (view == "search" && category_buttons.has_key (category)) {
                category_buttons[category].clicked ();
            } else if (view == "search" && query != "") {
                gtk_search_entry.text = query;
            }
            int64 deadline = GLib.get_monotonic_time () + SETTLE_MS * 1000;
            while ((!installed_settled || !discover_settled || !web_settled) && GLib.get_monotonic_time () < deadline) {
                GLib.Timeout.add (40, rebuild_window.callback);
                yield;
            }
            return main_window;
        }

        public Singularity.Startup.Plan build_plan (Singularity.Startup.Request request) {
            var plan = new Singularity.Startup.Plan ();
            plan.version = "store-1";
            if (request.kind == Singularity.Startup.RequestKind.SERVICE) {
                plan.main ("ready", Singularity.Startup.Category.PREPARE, (c) => {})
                    .reaches (Singularity.Startup.Milestone.SHELL_READY)
                    .reaches (Singularity.Startup.Milestone.CONTENT_READY)
                    .reaches (Singularity.Startup.Milestone.INTERACTIVE);
                return plan;
            }
            var window = plan.main ("window", Singularity.Startup.Category.SHELL, (c) => {
                show_window ();
                c.window = main_window;
            }).reaches (Singularity.Startup.Milestone.SHELL_READY);
            if (request.kind == Singularity.Startup.RequestKind.OPEN) {
                var files = request.files ();
                plan.main ("open-file", Singularity.Startup.Category.CONTENT, (c) => open_files (files))
                    .depends_on ("window")
                    .reaches (Singularity.Startup.Milestone.CONTENT_READY)
                    .reaches (Singularity.Startup.Milestone.INTERACTIVE);
            } else {
                window.reaches (Singularity.Startup.Milestone.CONTENT_READY).reaches (Singularity.Startup.Milestone.INTERACTIVE);
            }
            return plan;
        }

        public void handle_request (Singularity.Startup.Request request) {
            if (request.kind == Singularity.Startup.RequestKind.OPEN) open_files (request.files ());
            else show_window ();
        }

        private void show_window () {
            if (main_window != null) {
                main_window.present ();
                return;
            }

            main_window = new StoreWindow (this);
            main_stack = main_window.main_stack;
            web_catalog = new WebCatalog ();

            setup_toolbar ();
            setup_sidebar ();

            main_stack.transition_type = StackTransitionType.CROSSFADE;
            main_stack.transition_duration = 200;
            main_stack.add_css_class ("store-pages");
            var provider = new CssProvider ();
            provider.load_from_string (".singularity-app:not(.ssd-mode) .store-pages > scrolledwindow > viewport > *, .singularity-app:not(.ssd-mode) .store-pages > box > scrolledwindow > viewport > * { padding-top: 44px; } .singularity-app:not(.ssd-mode) .store-pages > box > spinner { margin-top: 44px; } .singularity-app:not(.ssd-mode) .store-pages > box > .singularity-skeleton-list { margin-top: 56px; }");
            StyleContext.add_provider_for_display (Gdk.Display.get_default (), provider, STYLE_PROVIDER_PRIORITY_USER + 1);

            setup_discover_view ();
            setup_charts_view ();
            setup_recent_view ();
            setup_search_view ();
            setup_installed_view ();
            setup_updates_view ();
            setup_detail_view ();
            setup_collection_view ();
            setup_plugins_view ();
            setup_web_view ();

            web_catalog.changed.connect (on_web_changed);
            web_settled = false;
            var catalog = web_catalog;
            catalog.refresh.begin (http_session, (obj, res) => {
                catalog.refresh.end (res);
                web_settled = true;
            });
            main_window.form_factor_changed.connect (() => on_web_changed ());

            main_window.set_content (main_stack);
            main_window.present ();
            if (!collection_started) {
                collection_started = true;
                connect_collection.begin ();
            }
            refresh_sources.begin ();
            main_window.notify["is-active"].connect (() => {
                if (main_window.is_active) refresh_sources.begin ();
            });

            installed_load_then_discover = true;
            refresh_installed_async ();

            if (startup_view != null) {
                activate_action (startup_view, null);
                startup_view = null;
            }
            if (startup_query != null) {
                open_search (startup_query);
                startup_query = null;
            }
        }

        // ============================================================
        // Toolbar
        // ============================================================

        private void setup_toolbar () {
            main_window.add_bubble_icon ("sidebar-show-symbolic", "Toggle Sidebar", () => {
                main_window.set_sidebar_visible (!main_window.get_sidebar_visible ());
            });

            back_button = main_window.add_bubble_icon ("go-previous-symbolic", "Back",
                                                      () => on_back_clicked ());
            back_button.visible = false;
            var back = new SimpleAction ("back", null);
            back.set_enabled (false);
            back.activate.connect (() => on_back_clicked ());
            add_action (back);
            back_button.notify["visible"].connect (() => back.set_enabled (back_button.visible));

            var search_bubble = main_window.add_bubble_search (_("Search Apps…"), (t) => {
                current_search_query = t.strip ();
                if (search_timeout_id != 0) {
                    Source.remove (search_timeout_id);
                    search_timeout_id = 0;
                }
                if (current_search_query == "") {
                    show_view (current_nav);
                    back_button.visible = false;
                    return;
                }
                search_timeout_id = Timeout.add (200, do_search_timeout);
            });
            gtk_search_entry = search_bubble.entry;
            // Type-ahead: start typing anywhere in the window to focus search.
            gtk_search_entry.set_key_capture_widget (main_window);

            var find = new SimpleAction ("find", null);
            find.activate.connect (() => search_bubble.grab_focus_entry ());
            add_action (find);

            var toggle_sidebar = new SimpleAction ("toggle-sidebar", null);
            toggle_sidebar.activate.connect (() => {
                main_window.set_sidebar_visible (!main_window.get_sidebar_visible ());
            });
            add_action (toggle_sidebar);
        }

        private void on_back_clicked () {
            show_view (current_nav);
            back_button.visible = false;
            gtk_search_entry.text = "";
        }

        private void on_search_changed () {
            current_search_query = gtk_search_entry.text.strip ();
            if (search_timeout_id != 0) {
                Source.remove (search_timeout_id);
                search_timeout_id = 0;
            }
            if (current_search_query == "") {
                show_view (current_nav);
                back_button.visible = false;
                return;
            }
            search_timeout_id = Timeout.add (200, do_search_timeout);
        }

        private bool do_search_timeout () {
            search_timeout_id = 0;
            if (current_search_query != "") {
                do_search (current_search_query);
            }
            return false;
        }

        // ============================================================
        // Sidebar  - uses AppSidebar from libsingularity
        // ============================================================

        private void setup_sidebar () {
            var sidebar = main_window.sidebar;
            var box = sidebar.box;

            collection_btn = make_sidebar_button (_("Singularity"), "view-grid-symbolic");
            collection_btn.visible = false;
            collection_btn.clicked.connect (() => {
                set_sidebar_active (collection_btn);
                current_nav = "collection";
                show_view ("collection");
                gtk_search_entry.text = "";
                back_button.visible = false;
            });
            box.append (collection_btn);

            var featured_btn = make_sidebar_button ("Featured", "starred-symbolic");
            featured_btn.clicked.connect (() => {
                set_sidebar_active (featured_btn);
                current_nav = "discover";
                show_view ("discover");
                gtk_search_entry.text = "";
                back_button.visible = false;
            });
            box.append(featured_btn);

            var popular_btn = make_sidebar_button ("Popular", "view-list-symbolic");
            popular_btn.clicked.connect (() => {
                set_sidebar_active (popular_btn);
                current_nav = "charts";
                show_view ("charts");
                gtk_search_entry.text = "";
                back_button.visible = false;
            });
            box.append(popular_btn);

            var recent_btn = make_sidebar_button ("Recently Updated", "software-update-available-symbolic");
            recent_btn.clicked.connect (() => {
                set_sidebar_active (recent_btn);
                current_nav = "recent";
                show_view ("recent");
                gtk_search_entry.text = "";
                back_button.visible = false;
            });
            box.append(recent_btn);

            var web_btn = make_sidebar_button (_("Web"), "web-browser-symbolic");
            web_btn.clicked.connect (() => {
                set_sidebar_active (web_btn);
                current_nav = "web";
                show_view ("web");
                gtk_search_entry.text = "";
                back_button.visible = false;
            });
            box.append (web_btn);
            add_nav_action ("show-web", web_btn);

            box.append(new Separator (Orientation.HORIZONTAL));

            // ── Categories ───────────────────────────────────────────
            box.append(new Singularity.Widgets.SidebarSectionLabel ("Categories"));

            string[] cat_labels = {
                "Education", "Games", "Graphics", "Internet", "Office",
                "Science", "System", "Video & Audio", "Development"
            };
            string[] cat_ids = {
                "Education", "Game", "Graphics", "Network", "Office",
                "Science", "System", "Video", "Development"
            };
            string[] cat_icons = {
                "accessories-dictionary-symbolic",
                "applications-games-symbolic",
                "applications-graphics-symbolic",
                "network-workgroup-symbolic",
                "x-office-document-symbolic",
                "applications-science-symbolic",
                "applications-system-symbolic",
                "video-x-generic-symbolic",
                "applications-engineering-symbolic"
            };

            for (int i = 0; i < cat_labels.length; i++) {
                string lbl_text  = cat_labels[i];
                string cat_id    = cat_ids[i];
                string icon_name = cat_icons[i];
                var cat_btn = make_sidebar_button (lbl_text, icon_name);
                cat_btn.clicked.connect (() => {
                    set_sidebar_active (cat_btn);
                    browse_category (cat_id);
                    gtk_search_entry.text = "";
                });
                box.append(cat_btn);
                category_buttons[cat_id] = cat_btn;
            }

            box.append(new Separator (Orientation.HORIZONTAL));

            // ── Library ──────────────────────────────────────────────
            var installed_btn = make_sidebar_button ("Installed", "computer-symbolic");
            installed_btn.clicked.connect (() => {
                set_sidebar_active (installed_btn);
                current_nav = "installed";
                show_view ("installed");
                gtk_search_entry.text = "";
                back_button.visible = false;
            });
            box.append(installed_btn);

            var updates_btn = make_sidebar_button ("Updates", "software-update-available-symbolic");
            updates_btn.clicked.connect (() => {
                set_sidebar_active (updates_btn);
                current_nav = "updates";
                show_view ("updates");
                gtk_search_entry.text = "";
                back_button.visible = false;
            });
            box.append(updates_btn);

            var plugins_btn = make_sidebar_button (_("Plugins"), "application-x-addon-symbolic");
            plugins_btn.clicked.connect (() => {
                set_sidebar_active (plugins_btn);
                current_nav = "plugins";
                show_view ("plugins");
                gtk_search_entry.text = "";
                back_button.visible = false;
            });
            box.append (plugins_btn);
            add_nav_action ("show-plugins", plugins_btn);

            add_nav_action ("show-collection", collection_btn);
            add_nav_action ("show-featured", featured_btn);
            add_nav_action ("show-popular", popular_btn);
            add_nav_action ("show-recent", recent_btn);
            add_nav_action ("show-installed", installed_btn);
            add_nav_action ("show-updates", updates_btn);

            main_window.set_sidebar (sidebar);
            main_window.set_sidebar_visible (true);

            set_sidebar_active (featured_btn);
        }

        private Button make_sidebar_button (string label, string icon_name) {
            return new Singularity.Widgets.SidebarRow (icon_name, label);
        }

        private void set_sidebar_active (Sit.Button btn) {
            if (sidebar_active_btn is Singularity.Widgets.SidebarRow) {
                ((Singularity.Widgets.SidebarRow) sidebar_active_btn).set_active (false);
            }
            sidebar_active_btn = btn;
            if (btn is Singularity.Widgets.SidebarRow) {
                ((Singularity.Widgets.SidebarRow) btn).set_active (true);
            }
        }

        // ============================================================
        // Navigation
        // ============================================================

        private void show_view (string view_id) {
            main_stack.visible_child_name = view_id;

            if (view_id == "discover" && !discover_loaded) {
                load_discover ();
            } else if (view_id == "charts" && !charts_loaded) {
                load_charts ();
            } else if (view_id == "recent" && !recent_loaded) {
                load_recent ();
            } else if (view_id == "installed") {
                installed_load_then_discover = false;
                refresh_installed_async ();
            } else if (view_id == "updates") {
                refresh_updates_async ();
                refresh_collection.begin ();
            } else if (view_id == "collection") {
                load_collection.begin ();
            } else if (view_id == "plugins") {
                plugins_page.ensure_loaded ();
            } else if (view_id == "web") {
                populate_web ();
            }
        }

        // ============================================================
        // Discover view
        // ============================================================

        private void setup_discover_view () {
            var outer = new Box (Orientation.VERTICAL, 0);

            discover_spinner = make_spinner ();
            discover_spinner.visible = false;
            outer.append (discover_spinner);
            discover_skeleton = Singularity.Widgets.Skeleton.list (8);
            discover_skeleton.vexpand = true;
            outer.append (discover_skeleton);

            discover_box = new Box (Orientation.VERTICAL, 0);
            discover_box.margin_start  = 12;
            discover_box.margin_end    = 12;
            discover_box.margin_top    = 8;
            discover_box.margin_bottom = 24;

            discover_scroll = new ScrolledWindow ();
            discover_scroll.set_child (discover_box);
            discover_scroll.vexpand = true;
            discover_scroll.visible = false;
            outer.append (discover_scroll);

            main_stack.add_named (outer, "discover");
        }

        private void load_discover () {
            discover_loaded = true;
            discover_settled = false;
            discover_skeleton.visible = true;
            discover_skeleton.opacity = 1.0;
            discover_scroll.visible   = false;
            clear_box (discover_box);

            var msg = new Soup.Message ("GET",
                "https://flathub.org/api/v2/collection/popular?page=1&per_page=18");
            http_session.send_and_read_async.begin (msg, GLib.Priority.DEFAULT, null,
                on_discover_response);
        }

        private void on_discover_response (Object? obj, AsyncResult res) {
            discover_settled = true;
            try {
                var bytes    = http_session.send_and_read_async.end (res);
                var json_str = (string) bytes.get_data ();
                var parser   = new Json.Parser ();
                parser.load_from_data (json_str);
                var root = parser.get_root ();
                if (root == null || root.get_node_type () != Json.NodeType.OBJECT) {
                    show_discover_error (); return;
                }
                var root_obj = root.get_object ();
                if (!root_obj.has_member ("hits")) {
                    show_discover_error (); return;
                }
                populate_discover (root_obj.get_array_member ("hits"));
            } catch (Error e) {
                warning ("Discover error: %s", e.message);
                show_discover_error ();
            }
        }

        private void populate_discover (Json.Array hits) {
            discover_spinner.spinning = false;
            discover_spinner.visible  = false;
            clear_box (discover_box);

            if (hits.get_length () == 0) {
                show_discover_error (); return;
            }
            discover_hits = hits;

            var kind = main_window.form_factor;
            if (kind == Singularity.FormFactorKind.TV) {
                populate_discover_tv (hits);
                return;
            }

            // Featured hero section - horizontal scroll of banner cards
            discover_box.append (make_section_label ("Editor's Picks"));

            var hero_scroll = new ScrolledWindow ();
            hero_scroll.vscrollbar_policy = PolicyType.NEVER;
            hero_scroll.hscrollbar_policy = PolicyType.AUTOMATIC;
            var hero_box = new Box (Orientation.HORIZONTAL, 12);
            hero_box.margin_bottom = 8;
            int hero_count = int.min (3, (int) hits.get_length ());
            for (int i = 0; i < hero_count; i++) {
                var info = parse_app (hits.get_object_element (i));
                var hcard = make_hero_card (info);
                hero_box.append (hcard);
            }
            hero_scroll.set_child (hero_box);
            discover_box.append (hero_scroll);

            if (kind != Singularity.FormFactorKind.TV) append_web_highlights (discover_box, _("Web Apps"), kind);
            append_source_sections (discover_box);

            // New & Noteworthy - vertical list
            var new_lbl = make_section_label ("New & Noteworthy");
            new_lbl.margin_top = 20;
            discover_box.append (new_lbl);

            int new_end = int.min (hero_count + 8, (int) hits.get_length ());
            for (int i = hero_count; i < new_end; i++) {
                discover_box.append (make_app_card (parse_app (hits.get_object_element (i))));
            }

            // Top Free Apps - vertical list
            if ((int) hits.get_length () > new_end) {
                var top_lbl = make_section_label ("Top Free Apps");
                top_lbl.margin_top = 20;
                discover_box.append (top_lbl);

                int top_end = int.min (new_end + 7, (int) hits.get_length ());
                for (int i = new_end; i < top_end; i++) {
                    discover_box.append (make_app_card (parse_app (hits.get_object_element (i))));
                }
            }

            Singularity.Widgets.Skeleton.reveal (discover_skeleton, discover_scroll);
        }

        private void populate_discover_tv (Json.Array hits) {
            discover_box.spacing = 24;
            discover_box.margin_start = 32;
            discover_box.margin_end = 32;
            var picks = web_catalog.highlights (Singularity.FormFactorKind.TV);
            if (picks.length > 0) {
                var web = new Singularity.Widgets.MediaShelf (_("For Your TV"), 132);
                web.bare = true;
                for (uint i = 0; i < picks.length; i++) {
                    var entry = picks[i];
                    var art = web.append_tile ("web-browser", entry.name, entry.installed ? _("Installed") : _("Web app"));
                    if (entry.icon != "") load_icon_async (art.icon, entry.icon);
                }
                web.item_activated.connect ((i) => activate_web (picks[i]));
                discover_box.append (web);
            }
            int total = (int) hits.get_length ();
            string[] titles = { _("Editor's Picks"), _("New & Noteworthy"), _("Top Free Apps") };
            int[] ends = { int.min (6, total), int.min (14, total), int.min (22, total) };
            int start = 0;
            for (int s = 0; s < titles.length; s++) {
                if (ends[s] <= start) break;
                var shelf = new Singularity.Widgets.MediaShelf (titles[s], 132);
                shelf.bare = true;
                var ids = new GenericArray<string> ();
                for (int i = start; i < ends[s]; i++) {
                    var info = parse_app (hits.get_object_element (i));
                    ids.add (info.app_id);
                    var art = shelf.append_tile ("application-x-executable", info.name, info.summary);
                    if (info.icon_url != null && info.icon_url != "") load_icon_async (art.icon, info.icon_url);
                }
                shelf.item_activated.connect ((i) => {
                    if (ids[i] != "") show_app_detail (ids[i]);
                });
                discover_box.append (shelf);
                start = ends[s];
            }
            Singularity.Widgets.Skeleton.reveal (discover_skeleton, discover_scroll);
        }

        private void activate_web (WebEntry entry) {
            if (entry.installed) {
                web_catalog.open (entry);
                return;
            }
            string? error;
            main_window.add_toast (new Toast (_("Installing %s…").printf (entry.name)));
            web_catalog.install (entry, () => {
                if (entry.installed) main_window.add_toast (new Toast (_("%s is installed").printf (entry.name)));
                return false;
            }, out error);
            if (error != null) main_window.add_toast (new Toast (error));
        }

        private void show_discover_error () {
            discover_loaded = false;
            discover_spinner.spinning = false;
            discover_spinner.visible  = false;
            discover_skeleton.visible = false;
            clear_box (discover_box);

            var err_page = new StatusPage ();
            err_page.vexpand = true;
            err_page.icon_name = "network-error";
            err_page.title = _("Could Not Connect to Flathub");
            err_page.description = _("Check your internet connection and try again.");

            var retry = new Button.with_label (_("Try Again"));
            retry.halign = Align.CENTER;
            retry.add_css_class ("pill");
            retry.add_css_class ("suggested-action");
            retry.clicked.connect (on_discover_retry);
            err_page.child = retry;

            discover_box.append (err_page);
            discover_scroll.visible = true;
        }

        private void on_discover_retry () {
            load_discover ();
        }

        // ============================================================
        // Charts view
        // ============================================================

        private void setup_charts_view () {
            var outer = new Box (Orientation.VERTICAL, 0);

            charts_spinner = make_spinner ();
            charts_spinner.visible = false;
            outer.append (charts_spinner);

            charts_box = new Box (Orientation.VERTICAL, 0);
            charts_box.margin_start  = 12;
            charts_box.margin_end    = 12;
            charts_box.margin_top    = 8;
            charts_box.margin_bottom = 24;

            charts_scroll = new ScrolledWindow ();
            charts_scroll.set_child (charts_box);
            charts_scroll.vexpand = true;
            outer.append (charts_scroll);

            main_stack.add_named (outer, "charts");
        }

        private void load_charts () {
            charts_loaded = true;
            charts_spinner.visible  = true;
            charts_spinner.spinning = true;
            charts_scroll.visible   = false;
            clear_box (charts_box);

            var msg = new Soup.Message ("GET",
                "https://flathub.org/api/v2/collection/popular?page=1&per_page=30");
            http_session.send_and_read_async.begin (msg, GLib.Priority.DEFAULT, null,
                on_charts_response);
        }

        private void on_charts_response (Object? obj, AsyncResult res) {
            try {
                var bytes    = http_session.send_and_read_async.end (res);
                var json_str = (string) bytes.get_data ();
                var parser   = new Json.Parser ();
                parser.load_from_data (json_str);
                var root_obj = parser.get_root ().get_object ();

                charts_spinner.spinning = false;
                charts_spinner.visible  = false;

                var hits = root_obj.get_array_member ("hits");
                for (uint i = 0; i < hits.get_length (); i++) {
                    charts_box.append (make_app_card (parse_app (hits.get_object_element (i))));
                }
                charts_scroll.visible = true;
            } catch (Error e) {
                warning ("Charts error: %s", e.message);
                charts_loaded = false;
                charts_spinner.spinning = false;
                charts_spinner.visible  = false;
                charts_scroll.visible   = true;
            }
        }

        // ============================================================
        // Recently Updated view
        // ============================================================

        private void setup_recent_view () {
            var outer = new Box (Orientation.VERTICAL, 0);

            recent_spinner = make_spinner ();
            recent_spinner.visible = false;
            outer.append (recent_spinner);

            recent_box = new Box (Orientation.VERTICAL, 0);
            recent_box.margin_start  = 12;
            recent_box.margin_end    = 12;
            recent_box.margin_top    = 8;
            recent_box.margin_bottom = 24;

            recent_scroll = new ScrolledWindow ();
            recent_scroll.set_child (recent_box);
            recent_scroll.vexpand = true;
            recent_scroll.visible = false;
            outer.append (recent_scroll);

            main_stack.add_named (outer, "recent");
        }

        private void load_recent () {
            recent_loaded = true;
            recent_spinner.visible  = true;
            recent_spinner.spinning = true;
            recent_scroll.visible   = false;
            clear_box (recent_box);

            var msg = new Soup.Message ("GET",
                "https://flathub.org/api/v2/collection/recently-updated?page=1&per_page=30");
            http_session.send_and_read_async.begin (msg, GLib.Priority.DEFAULT, null,
                on_recent_response);
        }

        private void on_recent_response (Object? obj, AsyncResult res) {
            try {
                var bytes    = http_session.send_and_read_async.end (res);
                var json_str = (string) bytes.get_data ();
                var parser   = new Json.Parser ();
                parser.load_from_data (json_str);
                var root = parser.get_root ();

                recent_spinner.spinning = false;
                recent_spinner.visible  = false;

                Json.Array? hits = null;
                if (root != null && root.get_node_type () == Json.NodeType.OBJECT) {
                    var ro = root.get_object ();
                    if (ro.has_member ("hits")) hits = ro.get_array_member ("hits");
                } else if (root != null && root.get_node_type () == Json.NodeType.ARRAY) {
                    hits = root.get_array ();
                }

                if (hits != null) {
                    for (uint i = 0; i < hits.get_length (); i++) {
                        recent_box.append (make_app_card (parse_app (hits.get_object_element (i))));
                    }
                }
                recent_scroll.visible = true;
            } catch (Error e) {
                warning ("Recent error: %s", e.message);
                recent_loaded = false;
                recent_spinner.spinning = false;
                recent_spinner.visible  = false;
                recent_scroll.visible   = true;
            }
        }

        // ============================================================
        // Search / category-browse view  (shared)
        // ============================================================

        private void setup_search_view () {
            var outer = new Box (Orientation.VERTICAL, 0);

            search_spinner = make_spinner ();
            search_spinner.visible = false;
            outer.append (search_spinner);

            search_status = new StatusPage ();
            search_status.vexpand = true;
            search_status.visible = false;
            search_status_button = new Button ();
            search_status_button.halign = Align.CENTER;
            search_status_button.add_css_class ("pill");
            search_status_button.add_css_class ("suggested-action");
            search_status_button.clicked.connect (on_search_status_clicked);
            search_status.child = search_status_button;
            outer.append (search_status);

            search_result_box = new Box (Orientation.VERTICAL, 0);
            search_result_box.margin_start  = 12;
            search_result_box.margin_end    = 12;
            search_result_box.margin_top    = 8;
            search_result_box.margin_bottom = 24;

            search_scroll = new ScrolledWindow ();
            search_scroll.set_child (search_result_box);
            search_scroll.vexpand = true;
            search_scroll.visible = false;
            outer.append (search_scroll);

            main_stack.add_named (outer, "search");
        }

        private void show_search_view_loading () {
            search_spinner.visible  = true;
            search_spinner.spinning = true;
            search_status.visible   = false;
            search_scroll.visible   = false;
            clear_box (search_result_box);
        }

        private void show_search_status (string icon_name, string title, string description, bool clears) {
            search_status_clears = clears;
            search_status.icon_name = icon_name;
            search_status.title = title;
            search_status.description = description;
            search_status_button.label = clears ? _("Clear Search") : _("Try Again");
            search_status.visible = true;
        }

        private void on_search_status_clicked () {
            if (search_status_clears) {
                gtk_search_entry.text = "";
            } else if (current_category != "") {
                browse_category (current_category);
            } else if (current_search_query != "") {
                do_search (current_search_query);
            }
        }

        private void do_search (string query) {
            current_category = "";
            show_search_view_loading ();
            main_stack.visible_child_name = "search";
            back_button.visible = true;

            // Flathub API v2 search requires POST with a JSON body {"query": "..."}
            var builder = new Json.Builder ();
            builder.begin_object ();
            builder.set_member_name ("query");
            builder.add_string_value (query);
            builder.end_object ();
            var gen = new Json.Generator ();
            gen.set_root (builder.get_root ());
            var body_str = gen.to_data (null);

            var msg = new Soup.Message ("POST", "https://flathub.org/api/v2/search");
            msg.set_request_body_from_bytes ("application/json",
                new GLib.Bytes (body_str.data));
            http_session.send_and_read_async.begin (msg, GLib.Priority.DEFAULT, null,
                on_search_response);
        }

        private void on_search_response (Object? obj, AsyncResult res) {
            int local = current_category == "" ? append_collection_matches (current_search_query) : 0;
            try {
                var bytes    = http_session.send_and_read_async.end (res);
                var json_str = (string) bytes.get_data ();
                var parser   = new Json.Parser ();
                parser.load_from_data (json_str);
                var root = parser.get_root ();

                search_spinner.spinning = false;
                search_spinner.visible  = false;

                Json.Array? hits = null;
                if (root != null && root.get_node_type () == Json.NodeType.OBJECT) {
                    var ro = root.get_object ();
                    if (ro.has_member ("hits")) {
                        hits = ro.get_array_member ("hits");
                    }
                } else if (root != null && root.get_node_type () == Json.NodeType.ARRAY) {
                    hits = root.get_array ();
                }

                if (hits == null || hits.get_length () == 0) {
                    if (local > 0) {
                        search_scroll.visible = true;
                        return;
                    }
                    if (current_category != "") {
                        show_search_status ("system-search", _("No Apps Found"), _("This category has no apps right now."), false);
                    } else {
                        show_search_status ("system-search", _("No Apps Found"), _("Nothing on Flathub matches “%s”. Try other words.").printf (current_search_query), true);
                    }
                    return;
                }

                for (uint i = 0; i < hits.get_length (); i++) {
                    search_result_box.append (make_app_card (parse_app (hits.get_object_element (i))));
                }
                search_scroll.visible = true;
            } catch (Error e) {
                warning ("Search error: %s", e.message);
                search_spinner.spinning = false;
                search_spinner.visible  = false;
                if (local > 0) {
                    search_scroll.visible = true;
                    return;
                }
                show_search_status ("network-error", _("Could Not Connect to Flathub"), _("Check your internet connection and try again."), false);
            }
        }

        // ============================================================
        // Category browse
        // ============================================================

        private void browse_category (string category) {
            current_category = category;
            show_search_view_loading ();
            main_stack.visible_child_name = "search";

            var url = "https://flathub.org/api/v2/collection/category/" + category + "?page=1&per_page=30";
            var msg = new Soup.Message ("GET", url);
            http_session.send_and_read_async.begin (msg, GLib.Priority.DEFAULT, null,
                on_search_response);
        }

        // ============================================================
        // Installed view
        // ============================================================

        private void setup_installed_view () {
            var outer = new Box (Orientation.VERTICAL, 0);

            installed_status = new Label (_("Loading…"));
            installed_status.add_css_class ("dim-label");
            installed_status.halign = Align.CENTER;
            installed_status.valign = Align.CENTER;
            installed_status.vexpand = true;
            outer.append (installed_status);

            installed_box = new Box (Orientation.VERTICAL, 0);
            installed_box.margin_start  = 24;
            installed_box.margin_end    = 24;
            installed_box.margin_top    = 16;
            installed_box.margin_bottom = 24;

            installed_scroll = new ScrolledWindow ();
            installed_scroll.set_child (installed_box);
            installed_scroll.vexpand = true;
            installed_scroll.visible = false;
            outer.append (installed_scroll);

            installed_empty = new WelcomePage ();
            installed_empty.is_section = true;
            installed_empty.app_icon_name = "dev.sinty.store";
            installed_empty.title = _("Installed");
            installed_empty.subtitle = _("Apps you install from Flathub appear here");
            installed_empty.add_action ("user-bookmarks", _("Browse Featured"), _("Apps picked by the Flathub editors"), () => activate_action ("show-featured", null));
            installed_empty.add_action ("dev.sinty.store", _("Popular Apps"), _("The most downloaded apps on Flathub"), () => activate_action ("show-popular", null));
            installed_empty.add_action ("system-search", _("Search Flathub"), _("Find an app by its name"), () => activate_action ("find", null));
            installed_empty.vexpand = true;
            installed_empty.visible = false;
            outer.append (installed_empty);

            main_stack.add_named (outer, "installed");
        }

        private void refresh_installed_async () {
            installed_settled = false;
            installed_status.label   = _("Loading installed apps…");
            installed_status.visible = true;
            installed_scroll.visible = false;
            installed_empty.visible = false;
            Singularity.Async.dispatch (this, Singularity.Async.Qos.USER, (c) => {
                string[] ids = PackageTool.installed_ids ();
                return () => {
                    installed_app_ids = ids;
                    on_installed_loaded ();
                };
            });
        }

        private bool on_installed_loaded () {
            installed_settled = true;
            populate_installed_view ();
            if (installed_load_then_discover) {
                installed_load_then_discover = false;
                load_discover ();
            }
            return false;
        }

        private void populate_installed_view () {
            installed_status.visible = false;
            clear_box (installed_box);

            string[] ids = installed_app_ids;
            foreach (var sxi_id in sxi_installed.keys) {
                if (!(sxi_id in ids)) ids += sxi_id;
            }
            if (ids.length == 0) {
                installed_scroll.visible = false;
                installed_empty.visible = true;
                return;
            }
            installed_empty.visible = false;

            var list = new ListBox ();
            list.add_css_class ("boxed-list");
            list.selection_mode = SelectionMode.NONE;

            foreach (var app_id in ids) {
                if (app_id.strip () == "") continue;
                list.append (make_installed_row (app_id));
            }

            installed_box.append (list);
            installed_scroll.visible = true;
        }

        private ListBoxRow make_installed_row (string app_id) {
            var row  = new ListBoxRow ();
            var hbox = new Box (Orientation.HORIZONTAL, 12);
            hbox.margin_start  = 12;
            hbox.margin_end    = 12;
            hbox.margin_top    = 8;
            hbox.margin_bottom = 8;

            // Try to resolve real name/icon from .desktop file
            string display_name = app_id;
            GLib.Icon? gicon = null;
            var desktop_info = installed_info (app_id);
            if (desktop_info != null) {
                display_name = desktop_info.get_display_name () ?? app_id;
                gicon = desktop_info.get_icon ();
            } else if (sxi_installed.has_key (app_id)) {
                display_name = obj_str (sxi_installed[app_id], "name");
            }

            var icon = gicon != null
                ? new Image.from_gicon (gicon)
                : new Image.from_icon_name ("application-x-executable");
            icon.pixel_size = 48;
            icon.add_css_class ("store-app-icon");
            hbox.append (icon);

            var info_box = new Box (Orientation.VERTICAL, 4);
            info_box.hexpand = true;
            info_box.valign  = Align.CENTER;

            var name_lbl = new Label (display_name);
            name_lbl.xalign    = 0;
            name_lbl.add_css_class ("store-app-name");
            name_lbl.ellipsize = EllipsizeMode.END;
            info_box.append (name_lbl);

            var id_lbl = new Label (app_id);
            id_lbl.xalign = 0;
            id_lbl.add_css_class ("store-app-summary");
            info_box.append (id_lbl);

            hbox.append (info_box);

            var btn_box = new Box (Orientation.HORIZONTAL, 8);
            btn_box.valign = Align.CENTER;

            var open_btn = new Button.with_label (_("Open"));
            open_btn.add_css_class ("flat");
            open_btn.set_data<string> ("app-id", app_id);
            open_btn.clicked.connect (on_open_installed_clicked);
            btn_box.append (open_btn);

            var remove_btn = new Button.with_label (_("Remove"));
            remove_btn.add_css_class ("flat");
            remove_btn.add_css_class ("destructive-action");
            remove_btn.set_data<string> ("app-id", app_id);
            remove_btn.set_data<ListBoxRow> ("row", row);
            remove_btn.clicked.connect (on_remove_installed_clicked);
            btn_box.append (remove_btn);

            hbox.append (btn_box);
            row.set_child (hbox);
            return row;
        }

        private void on_open_installed_clicked (Button btn) {
            var app_id = btn.get_data<string> ("app-id");
            if (app_id != null) launch_app (app_id);
        }

        private void on_remove_installed_clicked (Button btn) {
            var app_id = btn.get_data<string> ("app-id");
            var row    = btn.get_data<ListBoxRow> ("row");
            if (app_id == null) return;
            if (sxi_installed.has_key (app_id)) {
                btn.sensitive = false;
                sxi.remove.begin (app_id, (obj, res) => {
                    try {
                        sxi.remove.end (res);
                        if (row != null) row.visible = false;
                    } catch (Error e) {
                        warning ("Remove error: %s", e.message);
                        btn.sensitive = true;
                    }
                });
                return;
            }
            try {
                Process.spawn_async (null, PackageTool.remove_argv (app_id), null, SpawnFlags.SEARCH_PATH, Singularity.BackgroundWork.lower, null);
                if (row != null) row.visible = false;
            } catch (Error e) {
                warning ("Remove error: %s", e.message);
            }
        }

        // ============================================================
        // Updates view
        // ============================================================

        private void setup_updates_view () {
            var outer = new Box (Orientation.VERTICAL, 0);

            updates_status = new Label (_("Checking for updates…"));
            updates_status.add_css_class ("dim-label");
            updates_status.halign = Align.CENTER;
            updates_status.valign = Align.CENTER;
            updates_status.vexpand = true;
            outer.append (updates_status);

            updates_box = new Box (Orientation.VERTICAL, 0);
            updates_box.margin_start  = 24;
            updates_box.margin_end    = 24;
            updates_box.margin_top    = 16;
            updates_box.margin_bottom = 24;

            updates_scroll = new ScrolledWindow ();
            updates_scroll.set_child (updates_box);
            updates_scroll.vexpand = true;
            updates_scroll.visible = false;
            outer.append (updates_scroll);

            updates_done = new WelcomePage ();
            updates_done.is_section = true;
            updates_done.app_icon_name = "dev.sinty.store";
            updates_done.title = _("Updates");
            updates_done.subtitle = _("All apps are up to date");
            updates_done.add_action ("emblem-synchronizing", _("Check Again"), _("Look for new versions now"), () => refresh_updates_async ());
            updates_done.add_action ("user-bookmarks", _("Browse Featured"), _("Apps picked by the Flathub editors"), () => activate_action ("show-featured", null));
            updates_done.add_action ("computer", _("Installed Apps"), _("Open or remove the apps you have"), () => activate_action ("show-installed", null));
            updates_done.vexpand = true;
            updates_done.visible = false;
            outer.append (updates_done);

            main_stack.add_named (outer, "updates");
        }

        private void refresh_updates_async () {
            updates_status.label   = _("Checking for updates…");
            updates_status.visible = true;
            updates_scroll.visible = false;
            updates_done.visible = false;
            Singularity.Async.dispatch (this, Singularity.Async.Qos.UTILITY, (c) => {
                var ids = UpdateBadge.list_update_ids ();
                return () => {
                    pending_update_ids = ids;
                    on_updates_checked ();
                };
            });
        }

        private static GLib.DesktopAppInfo? installed_info (string app_id) {
            var direct = new GLib.DesktopAppInfo (app_id + ".desktop");
            if (direct != null) return direct;
            string suffix = "-" + app_id + ".desktop";
            foreach (var info in GLib.AppInfo.get_all ()) {
                string? id = info.get_id ();
                if (id != null && id.has_prefix ("cpak-") && id.has_suffix (suffix)) return info as GLib.DesktopAppInfo;
            }
            return null;
        }

        private void load_update_identity (string app_id, Label name_lbl, Image icon) {
            var url = "https://flathub.org/api/v2/appstream/" +
                      GLib.Uri.escape_string (app_id, null, true);
            http_session.send_and_read_async.begin (new Soup.Message ("GET", url),
                GLib.Priority.DEFAULT, null, (obj, res) => {
                try {
                    var bytes = http_session.send_and_read_async.end (res);
                    var parser = new Json.Parser ();
                    parser.load_from_data ((string) bytes.get_data ());
                    var root = parser.get_root ();
                    if (root == null || root.get_node_type () != Json.NodeType.OBJECT) return;
                    var app_obj = root.get_object ();
                    var name = obj_str (app_obj, "name");
                    if (name != "") name_lbl.label = name;
                    var icon_url = obj_str (app_obj, "icon");
                    if (icon_url != "") load_icon_async (icon, icon_url);
                } catch (Error e) {
                    debug ("Update details for %s: %s", app_id, e.message);
                }
            });
        }

        private string[] sxi_update_ids () {
            string[] ids = {};
            foreach (var entry in sxi_apps.entries) {
                if (SxiClient.has_update (entry.value)) ids += entry.key;
            }
            return ids;
        }

        private string[] sxi_held_ids () {
            string[] ids = {};
            foreach (var entry in sxi_apps.entries) {
                if (!entry.value.has_member ("installed")) continue;
                string version;
                if (SxiClient.needs_system (entry.value, out version) != "") ids += entry.key;
            }
            return ids;
        }

        private Widget held_update_group (string[] held) {
            var group = new Box (Orientation.VERTICAL, 8);
            group.margin_top = 24;
            var title = new Label (_("Waiting for a System Update"));
            title.xalign = 0;
            title.add_css_class ("heading");
            group.append (title);
            var note = new Label (_("These updates need a newer version of Sinty OS. Update the system, then they install like any other update."));
            note.xalign = 0;
            note.wrap = true;
            note.add_css_class ("dim-label");
            group.append (note);
            var list = new ListBox ();
            list.add_css_class ("boxed-list");
            list.selection_mode = SelectionMode.NONE;
            foreach (var app_id in held) {
                var app = sxi_apps[app_id];
                var info = sxi_info (app);
                string version;
                string build = SxiClient.needs_system (app, out version);
                var row  = new ListBoxRow ();
                var hbox = new Box (Orientation.HORIZONTAL, 12);
                hbox.margin_start  = 12;
                hbox.margin_end    = 12;
                hbox.margin_top    = 8;
                hbox.margin_bottom = 8;
                var icon = new Image.from_icon_name ("application-x-executable");
                icon.pixel_size = 48;
                icon.add_css_class ("store-app-icon");
                if (info.icon_url != null) load_icon_async (icon, info.icon_url);
                hbox.append (icon);
                var text = new Box (Orientation.VERTICAL, 2);
                text.hexpand = true;
                text.valign = Align.CENTER;
                var name_lbl = new Label (info.name);
                name_lbl.xalign = 0;
                name_lbl.add_css_class ("store-app-name");
                name_lbl.ellipsize = EllipsizeMode.END;
                text.append (name_lbl);
                var why = new Label (held_reason (version, build));
                why.xalign = 0;
                why.wrap = true;
                why.add_css_class ("dim-label");
                text.append (why);
                hbox.append (text);
                hbox.append (system_update_button ());
                row.set_child (hbox);
                list.append (row);
            }
            group.append (list);
            return group;
        }

        private static string held_reason (string version, string build) {
            if (version != "") return _("Version %s needs Sinty OS %s or later").printf (version, build);
            return _("The new version needs Sinty OS %s or later").printf (build);
        }

        private static Button system_update_button () {
            var button = new Button.with_label (_("Update Sinty OS"));
            button.add_css_class ("flat");
            button.valign = Align.CENTER;
            button.clicked.connect (() => SxiClient.open_system_updates ());
            return button;
        }

        private bool on_updates_checked () {
            var sxi_updates = sxi_update_ids ();
            var held = sxi_held_ids ();
            int total = pending_update_ids.length + sxi_updates.length;
            UpdateBadge.publish (get_dbus_connection (), total);
            if (update_checker_autostart ().query_exists ()) wake_update_checker ();
            updates_status.visible = false;
            clear_box (updates_box);
            update_all_action.set_enabled (total > 0);

            if (total == 0 && held.length == 0) {
                updates_scroll.visible = false;
                updates_done.visible = true;
                return false;
            }
            updates_done.visible = false;

            if (total == 0) {
                updates_box.append (held_update_group (held));
                updates_scroll.visible = true;
                return false;
            }

            var update_all_btn = new Button.with_label (_("Update All"));
            update_all_btn.add_css_class ("suggested-action");
            update_all_btn.halign      = Align.END;
            update_all_btn.margin_bottom = 12;
            update_all_btn.clicked.connect (on_update_all_clicked);
            updates_box.append (update_all_btn);

            var list = new ListBox ();
            list.add_css_class ("boxed-list");
            list.selection_mode = SelectionMode.NONE;

            foreach (var app_id in pending_update_ids) {
                if (app_id.strip () == "") continue;

                var row  = new ListBoxRow ();
                var hbox = new Box (Orientation.HORIZONTAL, 12);
                hbox.margin_start  = 12;
                hbox.margin_end    = 12;
                hbox.margin_top    = 8;
                hbox.margin_bottom = 8;

                var update_info = installed_info (app_id);
                var icon = update_info != null && update_info.get_icon () != null
                    ? new Image.from_gicon (update_info.get_icon ())
                    : new Image.from_icon_name ("application-x-executable");
                icon.pixel_size = 48;
                icon.add_css_class ("store-app-icon");
                hbox.append (icon);

                var name_lbl = new Label (update_info != null ? update_info.get_name () : app_id);
                if (update_info == null) load_update_identity (app_id, name_lbl, icon);
                name_lbl.xalign    = 0;
                name_lbl.add_css_class ("store-app-name");
                name_lbl.hexpand   = true;
                name_lbl.valign    = Align.CENTER;
                name_lbl.ellipsize = EllipsizeMode.END;
                hbox.append (name_lbl);

                var update_btn = new Button.with_label (_("Update"));
                update_btn.add_css_class ("suggested-action");
                update_btn.add_css_class ("flat");
                update_btn.set_data<string> ("app-id", app_id);
                update_btn.clicked.connect (on_update_single_clicked);
                hbox.append (update_btn);

                row.set_child (hbox);
                list.append (row);
            }

            foreach (var app_id in sxi_updates) {
                var info = sxi_info (sxi_apps[app_id]);
                var row  = new ListBoxRow ();
                var hbox = new Box (Orientation.HORIZONTAL, 12);
                hbox.margin_start  = 12;
                hbox.margin_end    = 12;
                hbox.margin_top    = 8;
                hbox.margin_bottom = 8;

                var icon = new Image.from_icon_name ("application-x-executable");
                icon.pixel_size = 48;
                icon.add_css_class ("store-app-icon");
                if (info.icon_url != null) load_icon_async (icon, info.icon_url);
                hbox.append (icon);

                var name_lbl = new Label (info.name);
                name_lbl.xalign    = 0;
                name_lbl.add_css_class ("store-app-name");
                name_lbl.hexpand   = true;
                name_lbl.valign    = Align.CENTER;
                name_lbl.ellipsize = EllipsizeMode.END;
                hbox.append (name_lbl);

                var update_btn = new Button.with_label (_("Update"));
                update_btn.add_css_class ("suggested-action");
                update_btn.add_css_class ("flat");
                update_btn.clicked.connect (() => update_sxi (app_id, update_btn));
                hbox.append (update_btn);

                row.set_child (hbox);
                list.append (row);
            }

            updates_box.append (list);
            if (held.length > 0) updates_box.append (held_update_group (held));
            updates_scroll.visible = true;
            return false;
        }

        private void on_update_all_clicked () {
            string[] asking = {};
            foreach (var app_id in pending_update_ids) {
                var permissions = PackageTool.requested_permissions (app_id);
                if (permissions != null) asking += "%s: %s".printf (app_id, permissions);
            }
            if (asking.length == 0) {
                update_all (false);
                return;
            }
            var dialog = new ConfirmDialog (this, _("Allow New Permissions?"), null,
                _("These updates ask for permissions the apps did not have before:") + "\n\n" + string.joinv ("\n", asking),
                _("Allow and Update"), ConfirmDialog.ActionStyle.SUGGESTED);
            dialog.set_secondary (_("Update the Others"), ConfirmDialog.ActionStyle.DEFAULT);
            dialog.response.connect ((r) => {
                if (r == ConfirmDialog.Response.PRIMARY) update_all (true);
                else if (r == ConfirmDialog.Response.SECONDARY) update_all (false);
            });
            dialog.present ();
        }

        private void update_all (bool approve) {
            foreach (var use_cpak in PackageTool.update_all_tools ()) run_update (PackageTool.update_all_argv (use_cpak, approve));
            foreach (var app_id in sxi_update_ids ()) update_sxi (app_id, null);
        }

        private void update_sxi (string app_id, Button? btn) {
            if (btn != null) {
                btn.label     = _("Updating…");
                btn.sensitive = false;
                sxi_buttons[app_id] = btn;
                sxi.follow (app_id, btn);
            }
            sxi.install.begin (app_id, (obj, res) => {
                try {
                    sxi.install.end (res);
                } catch (Error e) {
                    on_sxi_finished (app_id, e.message);
                }
            });
        }

        private void run_update (string[] argv) {
            try {
                var launcher = new SubprocessLauncher (SubprocessFlags.NONE);
                launcher.set_child_setup (Singularity.BackgroundWork.lower);
                var proc = launcher.spawnv (argv);
                proc.wait_async.begin (null, (obj, res) => {
                    try {
                        proc.wait_async.end (res);
                    } catch (Error e) {
                        warning ("Update error: %s", e.message);
                    }
                    refresh_updates_async ();
                });
            } catch (Error e) {
                warning ("Update error: %s", e.message);
            }
        }

        private void on_update_single_clicked (Button btn) {
            var app_id = btn.get_data<string> ("app-id");
            if (app_id == null) return;
            var permissions = PackageTool.requested_permissions (app_id);
            if (permissions == null) {
                update_single (app_id, btn);
                return;
            }
            var dialog = new ConfirmDialog (this, _("Allow New Permissions?"), null,
                _("This update of %s asks for permissions the app did not have before: %s").printf (app_id, permissions),
                _("Allow and Update"), ConfirmDialog.ActionStyle.SUGGESTED);
            dialog.response.connect ((r) => {
                if (r == ConfirmDialog.Response.PRIMARY) update_single (app_id, btn);
            });
            dialog.present ();
        }

        private void update_single (string app_id, Button btn) {
            run_update (PackageTool.update_argv (app_id));
            btn.label     = _("Updating…");
            btn.sensitive = false;
        }

        // ============================================================
        // Detail view
        // ============================================================

        private void setup_detail_view () {
            detail_box = new Box (Orientation.VERTICAL, 0);
            detail_box.margin_start  = 32;
            detail_box.margin_end    = 32;
            detail_box.margin_top    = 32;
            detail_box.margin_bottom = 32;

            install_log_expander = new Expander ("Show Installation Logs");
            install_log_expander.visible = false;
            install_log_expander.margin_top = 16;

            install_log_text = new TextView ();
            install_log_text.editable = false;
            install_log_text.cursor_visible = false;
            install_log_text.add_css_class ("monospace");
            install_log_text.set_size_request (-1, 100);

            var log_scroll = new ScrolledWindow ();
            log_scroll.set_child (install_log_text);
            log_scroll.set_size_request (-1, 100);
            log_scroll.propagate_natural_height = true;
            install_log_expander.set_child (log_scroll);
            detail_scroll = new ScrolledWindow ();
            detail_scroll.set_child (detail_box);
            main_stack.add_named (detail_scroll, "detail");
        }

        private void show_app_detail (string app_id) {
            current_detail_app_id         = app_id;
            main_stack.visible_child_name = "detail";
            back_button.visible           = true;
            clear_box (detail_box);

            if (app_id.has_prefix (WebCatalog.ID_PREFIX)) {
                var entry = web_catalog.find (app_id);
                if (entry != null) {
                    detail_box.append (make_section_label (entry.name));
                    detail_box.append (make_web_card (entry));
                    return;
                }
            }

            if (sxi_apps.has_key (app_id)) {
                populate_detail (sxi_info (sxi_apps[app_id]));
                return;
            }
            if (source_apps.has_key (app_id)) {
                var info = source_apps[app_id];
                info.is_installed = is_app_installed (app_id);
                populate_detail (info);
                return;
            }

            var sp = make_spinner ();
            sp.margin_top = 80;
            detail_box.append (sp);

            var url = "https://flathub.org/api/v2/appstream/" +
                      GLib.Uri.escape_string (app_id, null, true);
            var msg = new Soup.Message ("GET", url);
            http_session.send_and_read_async.begin (msg, GLib.Priority.DEFAULT, null,
                on_detail_response);
        }

        private void on_detail_response (Object? obj, AsyncResult res) {
            try {
                var bytes    = http_session.send_and_read_async.end (res);
                var json_str = (string) bytes.get_data ();
                var parser   = new Json.Parser ();
                parser.load_from_data (json_str);
                var root = parser.get_root ();
                if (root == null || root.get_node_type () != Json.NodeType.OBJECT) {
                    show_detail_error (_("Flathub sent no details for this app.")); return;
                }
                var app_obj = root.get_object ();
                var info    = new AppInfo ();
                info.app_id = obj_str (app_obj, "id");
                if (info.app_id == "") info.app_id = current_detail_app_id;
                info.name   = obj_str (app_obj, "name");
                if (info.name == "") info.name = info.app_id;
                info.summary     = obj_str (app_obj, "summary");
                info.description = obj_str (app_obj, "description");
                info.developer   = obj_str (app_obj, "developer_name");
                info.version_str = app_obj.has_member ("currentReleaseVersion") ?
                    app_obj.get_string_member ("currentReleaseVersion") : null;
                info.icon_url    = app_obj.has_member ("icon") ?
                    app_obj.get_string_member ("icon") : null;
                info.is_installed = is_app_installed (info.app_id);

                // Parse screenshots - prefer the ~624px wide source
                if (app_obj.has_member ("screenshots")) {
                    var shots = app_obj.get_array_member ("screenshots");
                    var urls  = new GLib.GenericArray<string> ();
                    shots.foreach_element ((arr, i, node) => {
                        if (node.get_node_type () != Json.NodeType.OBJECT) return;
                        var shot = node.get_object ();
                        if (!shot.has_member ("sizes")) return;
                        var sizes = shot.get_array_member ("sizes");
                        string? best = null;
                        int best_w = 0;
                        sizes.foreach_element ((sarr, j, snode) => {
                            if (snode.get_node_type () != Json.NodeType.OBJECT) return;
                            var sz = snode.get_object ();
                            int w  = int.parse (obj_str (sz, "width"));
                            string src = obj_str (sz, "src");
                            if (src == "") return;
                            // target ~624px; pick the closest without going below 400
                            if (w >= 400 && (best == null || (w - 624).abs () < (best_w - 624).abs ())) {
                                best   = src;
                                best_w = w;
                            }
                        });
                        if (best != null) urls.add (best);
                    });
                    info.screenshot_urls = urls.data;
                }
                populate_detail (info);
            } catch (Error e) {
                warning ("Detail error: %s", e.message);
                show_detail_error (e.message);
            }
        }

        private void show_detail_error (string message) {
            clear_box (detail_box);
            var page = new StatusPage ();
            page.vexpand = true;
            page.icon_name = "network-error";
            page.title = _("Could Not Load App Details");
            page.description = message;
            var retry = new Button.with_label (_("Try Again"));
            retry.halign = Align.CENTER;
            retry.add_css_class ("pill");
            retry.add_css_class ("suggested-action");
            retry.clicked.connect (() => show_app_detail (current_detail_app_id));
            page.child = retry;
            detail_box.append (page);
        }

        private void populate_detail (AppInfo info) {
            clear_box (detail_box);

            // Header row
            var header = new Box (Orientation.HORIZONTAL, 24);
            header.margin_bottom = 24;

            var icon = new Image.from_icon_name ("application-x-executable");
            icon.pixel_size = 128;
            icon.add_css_class ("store-app-icon");
            icon.valign = Align.START;
            header.append (icon);

            var meta = new Box (Orientation.VERTICAL, 8);
            meta.hexpand = true;
            meta.valign  = Align.CENTER;

            var name_lbl = new Label (info.name);
            name_lbl.add_css_class ("title-1");
            name_lbl.xalign = 0;
            meta.append (name_lbl);
            if (info.official) meta.append (make_official_badge ());

            if (info.developer != "") {
                var dev_lbl = new Label (info.developer);
                dev_lbl.add_css_class ("dim-label");
                dev_lbl.xalign = 0;
                meta.append (dev_lbl);
            }

            if (info.summary != "") {
                var sum_lbl = new Label (strip_html (info.summary));
                sum_lbl.xalign         = 0;
                sum_lbl.wrap           = true;
                sum_lbl.max_width_chars = 60;
                meta.append (sum_lbl);
            }

            var action_box = new Box (Orientation.HORIZONTAL, 8);
            action_box.margin_top = 8;
            Json.Object? sxi_app = info.source == "sxi" && sxi_apps.has_key (info.app_id) ? sxi_apps[info.app_id] : null;
            string held_version = "";
            string held_build = sxi_app != null ? SxiClient.needs_system (sxi_app, out held_version) : "";
            if (held_build != "") {
                var held_lbl = new Label (held_reason (held_version, held_build));
                held_lbl.xalign = 0;
                held_lbl.wrap = true;
                held_lbl.add_css_class ("dim-label");
                meta.append (held_lbl);
            }

            if (info.is_installed) {
                if (info.source == "sxi" && sxi_apps.has_key (info.app_id) && SxiClient.has_update (sxi_apps[info.app_id])) {
                    var sxi_update_btn = new Button.with_label (_("Update"));
                    sxi_update_btn.add_css_class ("suggested-action");
                    string sxi_id = info.app_id;
                    sxi_update_btn.clicked.connect (() => update_sxi (sxi_id, sxi_update_btn));
                    action_box.append (sxi_update_btn);
                }
                var open_btn = new Button.with_label (_("Open"));
                open_btn.add_css_class ("suggested-action");
                open_btn.set_data<string> ("app-id", info.app_id);
                open_btn.clicked.connect (on_detail_open_clicked);
                action_box.append (open_btn);

                var remove_btn = new Button.with_label (_("Remove"));
                remove_btn.add_css_class ("destructive-action");
                remove_btn.set_data<string> ("app-id", info.app_id);
                remove_btn.clicked.connect (on_detail_remove_clicked);
                action_box.append (remove_btn);
            } else {
                if (sxi_app != null && !SxiClient.installable (sxi_app)) {
                    var system_btn = system_update_button ();
                    system_btn.remove_css_class ("flat");
                    system_btn.add_css_class ("suggested-action");
                    action_box.append (system_btn);
                } else {
                    var install_btn = new Button.with_label (_("Get"));
                    install_btn.add_css_class ("suggested-action");
                    install_btn.set_data<string> ("app-id", info.app_id);
                    install_btn.clicked.connect (on_detail_install_clicked);
                    action_box.append (install_btn);
                }
            }
            if (info.is_installed && held_build != "") action_box.append (system_update_button ());
            meta.append (action_box);
            var first_action = action_box.get_first_child ();
            if (first_action != null && main_window.form_factor == Singularity.FormFactorKind.TV) {
                Idle.add (() => {
                    first_action.grab_focus ();
                    return false;
                });
            }

            var rating_box = new Box (Orientation.HORIZONTAL, 4);
            rating_box.margin_top = 8;
            rating_box.visible    = false;
            meta.append (rating_box);

            if (info.version_str != null) {
                var ver_lbl = new Label (_("Version ") + info.version_str);
                ver_lbl.add_css_class ("dim-label");
                ver_lbl.add_css_class ("caption");
                ver_lbl.xalign = 0;
                meta.append (ver_lbl);
            }

            header.append (meta);
            detail_box.append (header);

            // Install logs (initially hidden, placed right under header for proximity to buttons)
            install_log_expander.visible = false;
            detail_box.append (install_log_expander);

            var sep = new Separator (Orientation.HORIZONTAL);
            sep.margin_bottom = 16;
            detail_box.append (sep);

            // Screenshot carousel (populated asynchronously below)
            if (info.screenshot_urls.length > 0) {
                var carousel = new Singularity.Widgets.ScreenshotCarousel (info.screenshot_urls);
                carousel.margin_bottom = 20;
                detail_box.append (carousel);
                load_screenshots_async (info.app_id, info.screenshot_urls, carousel);
            }

            if (info.description != null && info.description != "") {
                var desc_lbl = new Label (strip_html (info.description));
                desc_lbl.xalign     = 0;
                desc_lbl.wrap       = true;
                desc_lbl.selectable = main_window.form_factor != Singularity.FormFactorKind.TV;
                desc_lbl.use_markup = false;
                detail_box.append (desc_lbl);
            }

            if (info.icon_url != null) {
                load_icon_async (icon, info.icon_url);
            }

            // Permissions section (Play Store style)
            if (info.source == "sxi" || info.source == "source") return;
            var perm_box = new Box (Orientation.VERTICAL, 8);
            perm_box.margin_top = 24;
            detail_box.append (perm_box);
            load_permissions_async (info.app_id, perm_box);

            // Load ODRS ratings and reviews
            load_odrs_data (info.app_id, rating_box, detail_box);
        }

        private void load_permissions_async (string app_id, Box target_box) {
            // Use Flathub Summary API which includes metadata permissions for all apps
            var url = "https://flathub.org/api/v2/summary/%s".printf (app_id);
            var msg = new Soup.Message ("GET", url);
            http_session.send_and_read_async.begin (msg, GLib.Priority.LOW, null, (obj, res) => {
                if (current_detail_app_id != app_id) return;
                try {
                    var bytes = http_session.send_and_read_async.end (res);
                    if (bytes == null || bytes.get_size () == 0) return;
                    var json_str = (string) bytes.get_data ();
                    var parser = new Json.Parser ();
                    parser.load_from_data (json_str);
                    var root = parser.get_root ();
                    if (root == null || root.get_node_type () != Json.NodeType.OBJECT) return;
                    var obj2 = root.get_object ();
                    if (!obj2.has_member ("metadata")) return;
                    var meta = obj2.get_object_member ("metadata");
                    if (!meta.has_member ("permissions")) return;
                    var perms_obj = meta.get_object_member ("permissions");

                    var title = new Label (_("Permissions"));
                    title.add_css_class ("title-4");
                    title.xalign = 0;
                    title.margin_top = 24;
                    title.margin_bottom = 8;
                    target_box.append (title);

                    var grid = new Grid ();
                    grid.column_spacing = 12;
                    grid.row_spacing = 8;

                    int row = 0;

                    if (perms_obj.has_member ("shared")) {
                        var shared = perms_obj.get_array_member ("shared");
                        shared.foreach_element ((a, i, node) => {
                            string? icon = null;
                            string? label = null;
                            var val = node.get_string ();
                            if (val == "network") { icon = "network-transmit-receive-symbolic"; label = "Full Network Access"; }
                            else if (val == "ipc") { icon = "system-run-symbolic"; label = "Inter-process Communication"; }

                            if (icon != null) {
                                var p_icon = new Image.from_icon_name (icon);
                                p_icon.pixel_size = 16;
                                p_icon.add_css_class ("dim-label");
                                grid.attach (p_icon, 0, row, 1, 1);
                                var p_lbl = new Label (label);
                                p_lbl.xalign = 0;
                                p_lbl.add_css_class ("caption");
                                grid.attach (p_lbl, 1, row, 1, 1);
                                row++;
                            }
                        });
                    }
                    if (perms_obj.has_member ("sockets")) {
                        var sockets = perms_obj.get_array_member ("sockets");
                        sockets.foreach_element ((a, i, node) => {
                            string? icon = null;
                            string? label = null;
                            var val = node.get_string ();
                            if (val == "wayland" || val == "x11") { icon = "video-display-symbolic"; label = "Display Access"; }
                            else if (val == "pulseaudio") { icon = "audio-volume-high-symbolic"; label = "Audio System Access"; }

                            if (icon != null) {
                                var p_icon = new Image.from_icon_name (icon);
                                p_icon.pixel_size = 16;
                                p_icon.add_css_class ("dim-label");
                                grid.attach (p_icon, 0, row, 1, 1);
                                var p_lbl = new Label (label);
                                p_lbl.xalign = 0;
                                p_lbl.add_css_class ("caption");
                                grid.attach (p_lbl, 1, row, 1, 1);
                                row++;
                            }
                        });
                    }
                    if (perms_obj.has_member ("devices")) {
                        var devices = perms_obj.get_array_member ("devices");
                        devices.foreach_element ((a, i, node) => {
                            if (node.get_string () == "all") {
                                var p_icon = new Image.from_icon_name ("input-mouse-symbolic");
                                p_icon.pixel_size = 16;
                                p_icon.add_css_class ("dim-label");
                                grid.attach (p_icon, 0, row, 1, 1);
                                var p_lbl = new Label (_("All Hardware Devices"));
                                p_lbl.xalign = 0;
                                p_lbl.add_css_class ("caption");
                                grid.attach (p_lbl, 1, row, 1, 1);
                                row++;
                            }
                        });
                    }
                    if (perms_obj.has_member ("filesystems")) {
                        var fs = perms_obj.get_array_member ("filesystems");
                        bool home = false, downloads = false;
                        fs.foreach_element ((a, i, node) => {
                            var val = node.get_string ();
                            if (val == "home") home = true;
                            if (val == "xdg-download") downloads = true;
                        });
                        if (home) {
                            var p_icon = new Image.from_icon_name ("folder-home-symbolic");
                            p_icon.pixel_size = 16;
                            p_icon.add_css_class ("dim-label");
                            grid.attach (p_icon, 0, row, 1, 1);
                            var p_lbl = new Label (_("Access to Home Files"));
                            p_lbl.xalign = 0;
                            p_lbl.add_css_class ("caption");
                            grid.attach (p_lbl, 1, row, 1, 1);
                            row++;
                        } else if (downloads) {
                            var p_icon = new Image.from_icon_name ("folder-download-symbolic");
                            p_icon.pixel_size = 16;
                            p_icon.add_css_class ("dim-label");
                            grid.attach (p_icon, 0, row, 1, 1);
                            var p_lbl = new Label (_("Access to Downloads"));
                            p_lbl.xalign = 0;
                            p_lbl.add_css_class ("caption");
                            grid.attach (p_lbl, 1, row, 1, 1);
                            row++;
                        }
                    }

                    if (row > 0) target_box.append (grid);
                    else target_box.remove (title); // Nothing interesting to show

                } catch (Error e) { warning ("Perms error: %s", e.message); }
            });
        }

        private void load_odrs_data (string app_id, Box rating_box, Box target_box) {
            // Some apps need ID cleaning for ODRS
            string clean_id = app_id;
            if (clean_id.has_suffix(".desktop")) clean_id = clean_id.replace(".desktop", "");

            // 1. Fetch Ratings (Global score)
            var ratings_url = "https://odrs.gnome.org/1.0/reviews/api/ratings/%s".printf (clean_id);
            var ratings_msg = new Soup.Message ("GET", ratings_url);
            http_session.send_and_read_async.begin (ratings_msg, GLib.Priority.LOW, null, (obj, res) => {
                if (current_detail_app_id != app_id) return;
                try {
                    var bytes = http_session.send_and_read_async.end (res);
                    if (bytes == null || bytes.get_size () == 0) {
                        warning ("ODRS ratings: Empty response for %s", clean_id);
                        return;
                    }
                    var json_str = (string) bytes.get_data ();
                    var parser = new Json.Parser ();
                    parser.load_from_data (json_str);
                    var root = parser.get_root ();
                    if (root == null || root.get_node_type () != Json.NodeType.OBJECT) return;
                    var obj2 = root.get_object ();

                    int64 total = obj2.has_member ("total") ? obj2.get_int_member ("total") : 0;
                    if (total == 0) {
                        warning ("ODRS ratings: Total is 0 for %s", clean_id);
                        return;
                    }

                    double average = 0;
                    if (obj2.has_member ("star5")) average += 5 * obj2.get_int_member ("star5");
                    if (obj2.has_member ("star4")) average += 4 * obj2.get_int_member ("star4");
                    if (obj2.has_member ("star3")) average += 3 * obj2.get_int_member ("star3");
                    if (obj2.has_member ("star2")) average += 2 * obj2.get_int_member ("star2");
                    if (obj2.has_member ("star1")) average += 1 * obj2.get_int_member ("star1");
                    average = average / total;

                    clear_box (rating_box);
                    for (int s = 0; s < (int)Math.round(average); s++) {
                        var star = new Label ("★");
                        star.add_css_class ("accent-label");
                        rating_box.append (star);
                    }
                    var score_btn = new Button.with_label (_("%.1f (%lld ratings)").printf (average, total));
                    score_btn.add_css_class ("flat");
                    score_btn.add_css_class ("caption");
                    score_btn.clicked.connect (() => {
                        var adj = detail_scroll.get_vadjustment ();
                        adj.set_value (adj.get_upper());
                    });
                    rating_box.append (score_btn);
                    rating_box.visible = true;
                } catch (Error e) {
                    warning ("Ratings error for %s: %s", clean_id, e.message);
                }
            });

            // 2. Fetch Reviews (Individual comments)
            var url = "https://odrs.gnome.org/1.0/reviews/api/fetch";
            var msg = new Soup.Message ("POST", url);
            // ODRS strictly requires a 40-character SHA1 user_hash and en_US-style locale.
            var body = "{\"app_id\":\"%s\",\"locale\":\"en_US\",\"distro\":\"SingularityOS\",\"user_hash\":\"da39a3ee5e6b4b0d3255bfef95601890afd80709\",\"limit\":10,\"version\":\"0\",\"karma\":0}".printf (clean_id);
            msg.set_request_body_from_bytes ("application/json", new GLib.Bytes (body.data));
            http_session.send_and_read_async.begin (msg, GLib.Priority.LOW, null, (obj, res) => {
                if (current_detail_app_id != app_id) return;
                try {
                    var bytes = http_session.send_and_read_async.end (res);
                    if (bytes == null || bytes.get_size () == 0) return;
                    var json_str = (string) bytes.get_data ();
                    var parser = new Json.Parser ();
                    parser.load_from_data (json_str);
                    var root = parser.get_root ();
                    if (root == null || root.get_node_type () != Json.NodeType.ARRAY) {
                        warning ("ODRS fetch for %s returned non-array: %s", clean_id, json_str);
                        return;
                    }
                    var arr = root.get_array ();
                    if (arr.get_length () == 0) {
                        warning ("No reviews found for %s", clean_id);
                        return;
                    }

                    var reviews_sep = new Separator (Orientation.HORIZONTAL);
                    reviews_sep.margin_top = 24;
                    reviews_sep.margin_bottom = 12;
                    target_box.append (reviews_sep);

                    var reviews_lbl = new Label (_("Reviews"));
                    reviews_lbl.add_css_class ("title-4");
                    reviews_lbl.xalign = 0;
                    reviews_lbl.margin_bottom = 12;
                    target_box.append (reviews_lbl);

                    arr.foreach_element ((a, i, node) => {
                        var obj2 = node.get_object ();
                        if (obj2 == null) return;
                        string reviewer = obj2.has_member ("user_display") ? obj2.get_string_member ("user_display") : "Anonymous";
                        string summary = obj2.has_member ("summary") ? obj2.get_string_member ("summary") : "";
                        string description = obj2.has_member ("description") ? obj2.get_string_member ("description") : "";
                        int64 rating = obj2.has_member ("rating") ? obj2.get_int_member ("rating") : 0;

                        var review_box = new Box (Orientation.VERTICAL, 6);
                        review_box.add_css_class ("store-review-card");
                        review_box.margin_bottom = 12;

                        var header_row = new Box (Orientation.HORIZONTAL, 8);
                        var reviewer_lbl = new Label (reviewer);
                        reviewer_lbl.add_css_class ("bold");
                        reviewer_lbl.xalign = 0;
                        reviewer_lbl.hexpand = true;
                        header_row.append (reviewer_lbl);

                        int stars = (int) Math.round (rating / 20.0);
                        var stars_str = new StringBuilder ();
                        for (int s = 0; s < stars.clamp (0, 5); s++) stars_str.append ("★");
                        var stars_lbl = new Label (stars_str.str);
                        stars_lbl.add_css_class ("accent-label");
                        header_row.append (stars_lbl);
                        review_box.append (header_row);

                        if (summary != "") {
                            var sum = new Label (summary);
                            sum.xalign = 0;
                            sum.add_css_class ("bold");
                            review_box.append (sum);
                        }
                        if (description != "") {
                            var desc = new Label (strip_html (description));
                            desc.xalign = 0;
                            desc.wrap = true;
                            desc.add_css_class ("dim-label");
                            review_box.append (desc);
                        }
                        target_box.append (review_box);
                    });
                } catch (Error e) {}
            });
        }

        private void on_detail_open_clicked (Button btn) {
            var app_id = btn.get_data<string> ("app-id");
            if (app_id != null) launch_app (app_id);
        }

        private void on_detail_remove_clicked (Button btn) {
            var app_id = btn.get_data<string> ("app-id");
            if (app_id == null) return;
            btn.label     = _("Removing…");
            btn.sensitive = false;
            remove_app.begin (app_id, btn);
        }

        private async void remove_app (string app_id, Button btn) {
            if (sxi_installed.has_key (app_id)) {
                try {
                    sxi.follow (app_id, btn);
                    yield sxi.remove (app_id);
                    btn.label = _("Removed");
                } catch (Error e) {
                    warning ("Remove error: %s", e.message);
                    btn.label = _("Remove");
                    btn.sensitive = true;
                }
                return;
            }
            try {
                var launcher = new SubprocessLauncher (SubprocessFlags.STDOUT_SILENCE | SubprocessFlags.STDERR_SILENCE);
                launcher.set_child_setup (Singularity.BackgroundWork.lower);
                var proc = launcher.spawnv (PackageTool.remove_argv (app_id));
                var work = Singularity.BackgroundWork.for_process (int.parse (proc.get_identifier ()));
                work.follow (btn);
                yield proc.wait_async ();
                work.finish ();
                if (proc.get_successful ()) {
                    btn.label = _("Removed");
                } else {
                    btn.label = _("Remove");
                    btn.sensitive = true;
                }
            } catch (Error e) {
                warning ("Remove error: %s", e.message);
                btn.label = _("Remove");
                btn.sensitive = true;
            }
            refresh_installed_async ();
        }

        private void on_detail_install_clicked (Button btn) {
            var app_id = btn.get_data<string> ("app-id");
            if (app_id == null) return;
            if (btn.get_data<bool> ("store-installed")) launch_app (app_id);
            else install_app (app_id, btn);
        }

        // ============================================================
        // Async icon loading
        // ============================================================

        private void load_screenshots_async (string app_id,
                                              string[] urls,
                                              Singularity.Widgets.ScreenshotCarousel carousel) {
            for (int i = 0; i < urls.length; i++) {
                int idx = i;
                var url = urls[i];
                var msg = new Soup.Message ("GET", url);
                http_session.send_and_read_async.begin (msg, GLib.Priority.LOW, null, (obj, res) => {
                    if (current_detail_app_id != app_id) return;
                    try {
                        var bytes = http_session.send_and_read_async.end (res);
                        carousel.set_image (idx, screenshot_texture_from_bytes (bytes));
                    } catch (Error e) { /* keep spinner */ }
                });
            }
        }

        private void load_icon_async (Sit.Image image, string icon_url) {
            image.set_data<string> ("icon-url", icon_url);
            if (icon_url.has_prefix ("/")) {
                File.new_for_path (icon_url).load_bytes_async.begin (null, (obj, res) => {
                    try {
                        var bytes = ((File) obj).load_bytes_async.end (res, null);
                        var stored = image.get_data<string> ("icon-url");
                        if (stored == icon_url) image.set_from_paintable (icon_paintable_from_bytes (bytes, image.pixel_size > 0 ? image.pixel_size : 64));
                    } catch (Error e) {
                        debug ("Icon %s: %s", icon_url, e.message);
                    }
                });
                return;
            }
            var msg = new Soup.Message ("GET", icon_url);
            http_session.send_and_read_async.begin (msg, GLib.Priority.LOW, null, (obj, res) => {
                try {
                    var bytes  = http_session.send_and_read_async.end (res);
                    int sz     = image.pixel_size > 0 ? image.pixel_size : 64;
                    var icon   = icon_paintable_from_bytes (bytes, sz);
                    var stored = image.get_data<string> ("icon-url");
                    if (stored != null && stored == icon_url) {
                        image.set_from_paintable (icon);
                    }
                } catch (Error e) { /* keep placeholder */ }
            });
        }

        // ============================================================
        // Widget helpers
        // ============================================================

        private Spinner make_spinner () {
            var s = new Spinner ();
            s.spinning = true;
            s.halign   = Align.CENTER;
            s.valign   = Align.CENTER;
            s.vexpand  = true;
            s.set_size_request (48, 48);
            return s;
        }

        private Label make_section_label (string text) {
            var lbl = new Label (text);
            lbl.add_css_class ("store-section-title");
            lbl.xalign      = 0;
            lbl.margin_start = 6;
            return lbl;
        }

        // Featured banner card - larger, horizontal scroll

        private Widget make_hero_card (AppInfo info) {
            var card = new Button ();
            card.add_css_class ("store-hero-card");
            card.add_css_class ("flat");
            card.halign = Align.START;
            card.width_request = 220;

            string captured_id = info.app_id;
            card.clicked.connect (() => {
                if (captured_id != "") show_app_detail (captured_id);
            });

            var vb = new Box (Orientation.VERTICAL, 8);
            vb.valign        = Align.CENTER;
            vb.margin_start  = 4;
            vb.margin_end    = 4;
            vb.margin_top    = 4;
            vb.margin_bottom = 4;

            var icon = new Image.from_icon_name ("application-x-executable");
            icon.pixel_size = 72;
            icon.add_css_class ("store-app-icon");
            icon.halign = Align.CENTER;
            vb.append (icon);

            var name_lbl = new Label (info.name);
            name_lbl.add_css_class ("store-app-name");
            name_lbl.xalign    = 0.5f;
            name_lbl.halign    = Align.CENTER;
            name_lbl.ellipsize = EllipsizeMode.END;
            name_lbl.margin_top = 8;
            vb.append (name_lbl);

            if (info.summary != "") {
                var sum_lbl = new Label (strip_html (info.summary));
                sum_lbl.add_css_class ("store-app-summary");
                sum_lbl.xalign         = 0.5f;
                sum_lbl.halign         = Align.CENTER;
                sum_lbl.wrap           = true;
                sum_lbl.lines          = 2;
                sum_lbl.max_width_chars = 22;
                vb.append (sum_lbl);
            }

            card.set_child (vb);

            if (info.icon_url != null) {
                load_icon_async (icon, info.icon_url);
            }
            return card;
        }

        // App list card - horizontal layout: icon | name+summary | Get button

        private Widget make_app_card (AppInfo info) {
            var card = new Box (Orientation.HORIZONTAL, 12);
            card.add_css_class ("store-app-card");
            card.hexpand = true;

            string captured_id        = info.app_id;
            bool   captured_installed = info.is_installed;
            Button? card_button = null;

            // Click anywhere on the card (except the button), open detail
            var gesture = new GestureClick ();
            gesture.released.connect ((n, x, y) => {
                var target = card.pick (x, y, PickFlags.DEFAULT);
                if (target != null && card_button != null && (target == card_button || target.is_ancestor (card_button))) return;
                if (captured_id != "") show_app_detail (captured_id);
            });
            card.add_controller (gesture);
            card.focusable = true;
            var keys = new EventControllerKey ();
            keys.key_pressed.connect ((val, code, state) => {
                if (card.get_focus_child () != null) return false;
                if (val != Gdk.Key.Return && val != Gdk.Key.KP_Enter && val != Gdk.Key.space) return false;
                if (captured_id != "") show_app_detail (captured_id);
                return true;
            });
            card.add_controller (keys);

            // Icon
            var icon = new Image.from_icon_name ("application-x-executable");
            icon.pixel_size = 64;
            icon.add_css_class ("store-app-icon");
            icon.valign = Align.CENTER;
            card.append (icon);

            // Name + developer + summary
            var info_box = new Box (Orientation.VERTICAL, 2);
            info_box.hexpand = true;
            info_box.valign  = Align.CENTER;

            var name_lbl = new Label (info.name);
            name_lbl.add_css_class ("store-app-name");
            name_lbl.xalign    = 0;
            name_lbl.ellipsize = EllipsizeMode.END;
            info_box.append (name_lbl);
            if (info.official) info_box.append (make_official_badge ());

            // Developer: use field if present, else extract from app_id
            string developer = info.developer;
            if (developer == "" && info.app_id != "") {
                string[] parts = info.app_id.split (".");
                if (parts.length >= 2) {
                    string raw = parts[1];
                    developer = raw.substring (0, 1).up () + raw.substring (1);
                }
            }
            if (developer != "") {
                var dev_lbl = new Label (developer);
                dev_lbl.add_css_class ("store-app-developer");
                dev_lbl.xalign    = 0;
                dev_lbl.ellipsize = EllipsizeMode.END;
                info_box.append (dev_lbl);
            }

            if (info.summary != "") {
                string clean = strip_html (info.summary);
                var sum_lbl = new Label (clean);
                sum_lbl.add_css_class ("store-app-summary");
                sum_lbl.xalign         = 0;
                sum_lbl.lines          = 2;
                sum_lbl.wrap           = true;
                sum_lbl.ellipsize      = EllipsizeMode.END;
                sum_lbl.max_width_chars = 50;
                info_box.append (sum_lbl);
            }

            card.append (info_box);

            // Install / Open button on far right
            var install_btn = new Button.with_label (captured_installed ? _("Open") : _("Get"));
            card_button = install_btn;
            install_btn.add_css_class ("store-install-btn");
            if (captured_installed) {
                install_btn.add_css_class ("installed");
            }
            install_btn.valign = Align.CENTER;
            Json.Object? sxi_app = info.source == "sxi" && sxi_apps.has_key (captured_id) ? sxi_apps[captured_id] : null;
            if (!captured_installed && sxi_app != null && !SxiClient.installable (sxi_app)) {
                string version;
                install_btn.label = _("Update Sinty OS");
                install_btn.tooltip_text = held_reason ("", SxiClient.needs_system (sxi_app, out version));
                install_btn.clicked.connect (() => SxiClient.open_system_updates ());
                card.append (install_btn);
                if (info.icon_url != null) load_icon_async (icon, info.icon_url);
                return card;
            }
            install_btn.clicked.connect (() => {
                if (captured_installed || install_btn.get_data<bool> ("store-installed")) {
                    launch_app (captured_id);
                } else {
                    install_app (captured_id, install_btn);
                }
            });
            card.append (install_btn);

            if (info.icon_url != null) {
                load_icon_async (icon, info.icon_url);
            }

            return card;
        }

        // ============================================================
        // Flatpak operations
        // ============================================================

        private void setup_web_view () {
            web_box = new Box (Orientation.VERTICAL, 0);
            web_box.margin_start  = 12;
            web_box.margin_end    = 12;
            web_box.margin_top    = 8;
            web_box.margin_bottom = 24;
            var scroll = new ScrolledWindow ();
            scroll.hscrollbar_policy = PolicyType.NEVER;
            scroll.vexpand = true;
            scroll.set_child (web_box);
            main_stack.add_named (scroll, "web");
        }

        private void on_web_changed () {
            if (main_stack.visible_child_name == "web") populate_web ();
            if (discover_hits != null) populate_discover (discover_hits);
        }

        private void populate_web () {
            clear_box (web_box);
            var kind = main_window.form_factor;
            var here = new GenericArray<WebEntry> ();
            var rest = new GenericArray<WebEntry> ();
            foreach (var entry in web_catalog.ranked (kind)) {
                if (entry.supports (kind)) here.add (entry);
                else rest.add (entry);
            }
            string title = kind == Singularity.FormFactorKind.TV ? _("For Your TV")
                : kind == Singularity.FormFactorKind.PHONE ? _("For Your Phone")
                : kind == Singularity.FormFactorKind.TABLET ? _("For Your Tablet")
                : _("For Your Computer");
            if (here.length > 0) {
                web_box.append (make_section_label (title));
                foreach (var entry in here) web_box.append (make_web_card (entry));
            }
            if (rest.length > 0) {
                var more = make_section_label (_("More Web Apps"));
                more.margin_top = 20;
                web_box.append (more);
                foreach (var entry in rest) web_box.append (make_web_card (entry));
            }
        }

        private void append_web_highlights (Box target, string title, Singularity.FormFactorKind kind) {
            var picks = web_catalog.highlights (kind);
            if (picks.length == 0) return;
            var lbl = make_section_label (title);
            lbl.margin_top = target.get_first_child () != null ? 20 : 0;
            target.append (lbl);
            var scroll = new ScrolledWindow ();
            scroll.vscrollbar_policy = PolicyType.NEVER;
            scroll.hscrollbar_policy = PolicyType.AUTOMATIC;
            var row = new Box (Orientation.HORIZONTAL, 12);
            row.margin_bottom = 8;
            foreach (var entry in picks) row.append (make_web_hero (entry));
            scroll.set_child (row);
            target.append (scroll);
        }

        private Widget make_web_hero (WebEntry entry) {
            var card = new Button ();
            card.add_css_class ("store-hero-card");
            card.add_css_class ("flat");
            card.halign = Align.START;
            card.width_request = 180;
            var vb = new Box (Orientation.VERTICAL, 8);
            vb.margin_start  = 4;
            vb.margin_end    = 4;
            vb.margin_top    = 4;
            vb.margin_bottom = 4;
            var icon = new Image.from_icon_name ("web-browser");
            icon.pixel_size = 72;
            icon.add_css_class ("store-app-icon");
            icon.halign = Align.CENTER;
            vb.append (icon);
            var name_lbl = new Label (entry.name);
            name_lbl.add_css_class ("store-app-name");
            name_lbl.halign = Align.CENTER;
            name_lbl.ellipsize = EllipsizeMode.END;
            name_lbl.margin_top = 8;
            vb.append (name_lbl);
            var sub = new Label (entry.installed ? _("Installed") : _("Web app"));
            sub.add_css_class ("store-app-summary");
            sub.halign = Align.CENTER;
            vb.append (sub);
            card.set_child (vb);
            card.clicked.connect (() => {
                if (entry.installed) {
                    web_catalog.open (entry);
                    return;
                }
                sub.label = _("Installing…");
                string? error;
                web_catalog.install (entry, () => {
                    sub.label = entry.installed ? _("Installed") : _("Web app");
                    return false;
                }, out error);
                if (error != null) {
                    sub.label = _("Web app");
                    main_window.add_toast (new Toast (error));
                }
            });
            if (entry.icon != "") load_icon_async (icon, entry.icon);
            return card;
        }

        private Widget make_web_card (WebEntry entry) {
            var card = new Box (Orientation.HORIZONTAL, 12);
            card.add_css_class ("store-app-card");
            card.hexpand = true;
            var icon = new Image.from_icon_name ("web-browser");
            icon.pixel_size = 64;
            icon.add_css_class ("store-app-icon");
            icon.valign = Align.CENTER;
            card.append (icon);
            var info_box = new Box (Orientation.VERTICAL, 2);
            info_box.hexpand = true;
            info_box.valign  = Align.CENTER;
            var name_lbl = new Label (entry.name);
            name_lbl.add_css_class ("store-app-name");
            name_lbl.xalign = 0;
            name_lbl.ellipsize = EllipsizeMode.END;
            info_box.append (name_lbl);
            var host_lbl = new Label (entry.host);
            host_lbl.add_css_class ("store-app-developer");
            host_lbl.xalign = 0;
            info_box.append (host_lbl);
            if (entry.summary != "") {
                var sum_lbl = new Label (entry.summary);
                sum_lbl.add_css_class ("store-app-summary");
                sum_lbl.xalign = 0;
                sum_lbl.wrap = true;
                sum_lbl.max_width_chars = 50;
                info_box.append (sum_lbl);
            }
            card.append (info_box);
            var remove_btn = new Button.from_icon_name ("user-trash-symbolic");
            remove_btn.add_css_class ("flat");
            remove_btn.valign = Align.CENTER;
            remove_btn.tooltip_text = _("Remove");
            remove_btn.visible = entry.installed;
            card.append (remove_btn);
            var btn = new Button.with_label (entry.installed ? _("Open") : _("Get"));
            btn.add_css_class ("store-install-btn");
            if (entry.installed) btn.add_css_class ("installed");
            btn.valign = Align.CENTER;
            btn.clicked.connect (() => {
                if (entry.installed) {
                    web_catalog.open (entry);
                    return;
                }
                btn.sensitive = false;
                btn.label = _("Installing…");
                string? error;
                web_catalog.install (entry, () => {
                    btn.sensitive = true;
                    bool done = entry.installed;
                    btn.label = done ? _("Open") : _("Get");
                    if (done) btn.add_css_class ("installed");
                    remove_btn.visible = done;
                    if (done) main_window.add_toast (new Toast (_("%s installed").printf (entry.name)));
                    return false;
                }, out error);
                if (error != null) {
                    btn.sensitive = true;
                    btn.label = _("Get");
                    main_window.add_toast (new Toast (error));
                }
            });
            remove_btn.clicked.connect (() => {
                web_catalog.uninstall (entry);
                btn.label = _("Get");
                btn.remove_css_class ("installed");
                remove_btn.visible = false;
            });
            card.append (btn);
            if (entry.icon != "") load_icon_async (icon, entry.icon);
            return card;
        }

        private PluginsPage plugins_page;

        private void setup_plugins_view () {
            plugins_page = new PluginsPage ();
            main_stack.add_named (plugins_page, "plugins");
        }

        private void setup_collection_view () {
            var outer = new Box (Orientation.VERTICAL, 0);

            collection_spinner = make_spinner ();
            collection_spinner.visible = false;
            outer.append (collection_spinner);

            collection_box = new Box (Orientation.VERTICAL, 0);
            collection_box.margin_start  = 12;
            collection_box.margin_end    = 12;
            collection_box.margin_top    = 8;
            collection_box.margin_bottom = 24;

            collection_scroll = new ScrolledWindow ();
            collection_scroll.set_child (collection_box);
            collection_scroll.vexpand = true;
            outer.append (collection_scroll);

            main_stack.add_named (outer, "collection");
        }

        private async void connect_collection () {
            yield sxi.open ();
            show_welcome ();
            sxi.changed.connect (() => load_collection.begin ());
            sxi.progress.connect (on_sxi_progress);
            sxi.finished.connect (on_sxi_finished);
            yield load_collection ();
            if (welcome != null) {
                string[] icons = {};
                foreach (var app in sxi_apps.values) {
                    var icon = obj_str (app, "icon");
                    if (icon != "") icons += icon;
                }
                welcome.set_collection_icons (icons);
            }
        }

        private void show_welcome () {
            if (store_settings == null || !store_settings.get_boolean ("show-welcome")) return;
            if (welcome != null) return;
            open_welcome ();
        }

        private void open_welcome () {
            welcome = new WelcomeDialog (this, main_window, sxi.available);
            welcome.discover_collection.connect (() => activate_action ("show-collection", null));
            welcome.dismissed.connect ((show_again) => {
                if (!show_again) store_settings.set_boolean ("show-welcome", false);
                welcome = null;
            });
            welcome.open_dialog ();
        }

        private async void load_collection () {
            collection_btn.visible = sxi.available;
            if (!sxi.available) return;
            var available = yield sxi.list_available ();
            var installed = yield sxi.list_installed ();
            sxi_apps.clear ();
            sxi_installed.clear ();
            if (installed != null) {
                installed.foreach_element ((arr, i, node) => {
                    if (node.get_node_type () != Json.NodeType.OBJECT) return;
                    var app = node.get_object ();
                    sxi_installed[obj_str (app, "id")] = app;
                });
            }
            if (available != null) {
                available.foreach_element ((arr, i, node) => {
                    if (node.get_node_type () != Json.NodeType.OBJECT) return;
                    var app = node.get_object ();
                    sxi_apps[obj_str (app, "id")] = app;
                });
            }
            populate_collection ();
            if (main_stack.visible_child_name == "installed") populate_installed_view ();
            if (current_nav == "updates") refresh_updates_async ();
            else if (update_checker_autostart ().query_exists ()) wake_update_checker ();
            refresh_collection.begin ();
        }

        private async void refresh_collection () {
            int64 now = get_monotonic_time ();
            if (!sxi.available || collection_refreshing) return;
            if (collection_refreshed_at != 0 && now - collection_refreshed_at < 5 * TimeSpan.MINUTE) return;
            collection_refreshing = true;
            collection_refreshed_at = now;
            try {
                yield sxi.refresh ();
            } catch (Error e) {
                warning ("Collection refresh: %s", e.message);
            }
            collection_refreshing = false;
        }

        private bool in_collection (Json.Object app, string name) {
            if (!app.has_member ("collections")) return false;
            var node = app.get_member ("collections");
            if (node.get_node_type () != Json.NodeType.ARRAY) return false;
            var list = node.get_array ();
            for (uint i = 0; i < list.get_length (); i++) {
                if (list.get_string_element (i) == name) return true;
            }
            return false;
        }

        private void populate_collection () {
            clear_box (collection_box);
            var ids = new Gee.ArrayList<string> ();
            ids.add_all (sxi_apps.keys);
            ids.sort ((a, b) => strcmp (obj_str (sxi_apps[a], "name").casefold (), obj_str (sxi_apps[b], "name").casefold ()));
            if (ids.size == 0) {
                var empty = new StatusPage ();
                empty.vexpand = true;
                empty.icon_name = "view-grid-symbolic";
                empty.title = _("No Apps Yet");
                empty.description = _("The collections you follow have not published any app.");
                collection_box.append (empty);
                return;
            }
            bool essentials = false;
            foreach (var id in ids) {
                if (!in_collection (sxi_apps[id], "essentials")) continue;
                if (!essentials) {
                    collection_box.append (make_section_label (_("Essentials")));
                    essentials = true;
                }
                collection_box.append (make_app_card (sxi_info (sxi_apps[id])));
            }
            bool more = false;
            foreach (var id in ids) {
                if (in_collection (sxi_apps[id], "essentials")) continue;
                if (!more) {
                    var label = make_section_label (essentials ? _("More Apps") : _("Apps"));
                    if (essentials) label.margin_top = 20;
                    collection_box.append (label);
                    more = true;
                }
                collection_box.append (make_app_card (sxi_info (sxi_apps[id])));
            }
        }

        private AppInfo sxi_info (Json.Object app) {
            var info = new AppInfo ();
            info.source      = "sxi";
            info.app_id      = obj_str (app, "id");
            info.name        = obj_str (app, "name");
            if (info.name == "") info.name = info.app_id;
            info.summary     = obj_str (app, "summary");
            info.description = obj_str (app, "description");
            var icon = obj_str (app, "icon");
            info.icon_url    = icon != "" ? icon : null;
            info.official    = app.has_member ("official") && app.get_boolean_member ("official");
            info.developer   = info.official ? "Singularity" : obj_str (app, "source");
            if (app.has_member ("releases")) {
                var releases = app.get_array_member ("releases");
                if (releases.get_length () > 0) {
                    info.version_str = obj_str (releases.get_object_element (0), "version");
                }
            }
            info.is_installed = sxi_installed.has_key (info.app_id);
            return info;
        }

        private Widget make_official_badge () {
            var badge = new Box (Orientation.HORIZONTAL, 4);
            badge.halign = Align.START;
            badge.add_css_class ("store-official-badge");
            var mark = new Image.from_icon_name ("emblem-ok-symbolic");
            mark.pixel_size = 12;
            badge.append (mark);
            badge.append (new Label (_("Singularity Collection")));
            badge.tooltip_text = _("Signed by Singularity and verified by this system");
            return badge;
        }

        private int append_collection_matches (string query) {
            string q = query.strip ().casefold ();
            if (q == "") return 0;
            int count = 0;
            foreach (var app in sxi_apps.values) {
                string haystack = "%s %s %s".printf (obj_str (app, "name"), obj_str (app, "summary"), obj_str (app, "id")).casefold ();
                if (!haystack.contains (q)) continue;
                search_result_box.append (make_app_card (sxi_info (app)));
                count++;
            }
            foreach (var info in source_apps.values) {
                string haystack = "%s %s %s".printf (info.name, info.summary, info.app_id).casefold ();
                if (!haystack.contains (q)) continue;
                info.is_installed = is_app_installed (info.app_id);
                search_result_box.append (make_app_card (info));
                count++;
            }
            return count;
        }

        private async void refresh_sources () {
            if (sources_busy) return;
            sources_busy = true;
            string key = "";
            Gee.ArrayList<Json.Object>? apps = null;
            try {
                key = yield Singularity.Async.run<string> ((c) => PackageTool.sources_key (), Singularity.Async.Qos.UTILITY);
                if (key != sources_key) {
                    apps = yield Singularity.Async.run<Gee.ArrayList<Json.Object>> ((c) => PackageTool.source_apps (), Singularity.Async.Qos.UTILITY);
                }
            } catch (Error e) {
                warning ("App sources: %s", e.message);
            }
            sources_busy = false;
            if (apps == null) return;
            sources_key = key;
            source_apps.clear ();
            foreach (var app in apps) {
                var info = source_info (app);
                source_apps[info.app_id] = info;
            }
            if (discover_hits != null) populate_discover (discover_hits);
            if (main_stack.visible_child_name == "search" && current_category == "" && current_search_query != "") do_search (current_search_query);
        }

        private AppInfo source_info (Json.Object app) {
            var info = new AppInfo ();
            info.source = "source";
            info.app_id = obj_str (app, "id");
            info.name = obj_str (app, "name");
            if (info.name == "") info.name = info.app_id;
            info.summary = obj_str (app, "summary");
            string title = obj_str (app, "source_title");
            info.developer = obj_str (app, "developer");
            if (info.developer == "") info.developer = title;
            info.category = title;
            var icon = obj_str (app, "icon");
            info.icon_url = icon != "" ? icon : null;
            info.is_installed = is_app_installed (info.app_id);
            return info;
        }

        private void append_source_sections (Box target) {
            var titles = new Gee.TreeMap<string, Gee.ArrayList<AppInfo>> ();
            foreach (var info in source_apps.values) {
                if (!titles.has_key (info.category)) titles[info.category] = new Gee.ArrayList<AppInfo> ();
                titles[info.category].add (info);
            }
            foreach (var entry in titles.entries) {
                var label = make_section_label (_("From %s").printf (entry.key));
                label.margin_top = 20;
                target.append (label);
                entry.value.sort ((a, b) => strcmp (a.name.casefold (), b.name.casefold ()));
                foreach (var info in entry.value) {
                    info.is_installed = is_app_installed (info.app_id);
                    target.append (make_app_card (info));
                }
            }
        }

        private void install_sxi (string app_id, Button? btn) {
            if (btn != null) {
                btn.label     = _("Installing…");
                btn.sensitive = false;
                sxi_buttons[app_id] = btn;
                sxi.follow (app_id, btn);
            }
            sxi.install.begin (app_id, (obj, res) => {
                try {
                    sxi.install.end (res);
                } catch (Error e) {
                    on_sxi_finished (app_id, e.message);
                }
            });
        }

        private void on_sxi_progress (string app_id, string stage, int64 done, int64 total) {
            var btn = sxi_buttons[app_id];
            if (btn == null) return;
            if (stage == "download" && total > 0) {
                btn.label = _("Installing… %d%%").printf ((int) (done * 100 / total));
            } else if (stage == "verify") {
                btn.label = _("Verifying…");
            }
        }

        private void on_sxi_finished (string app_id, string error) {
            var btn = sxi_buttons[app_id];
            sxi_buttons.unset (app_id);
            if (btn != null) {
                if (error == "") {
                    btn.label = _("Open");
                    btn.add_css_class ("installed");
                    btn.set_data<bool> ("store-installed", true);
                } else {
                    btn.label = _("Get");
                }
                btn.sensitive = true;
            }
            if (error != "") {
                warning ("Install error: %s", error);
                if (current_detail_app_id == app_id && main_stack.visible_child_name == "detail") {
                    install_log_text.buffer.text = error + "\n";
                    install_log_expander.visible = true;
                    install_log_expander.expanded = true;
                }
            }
        }

        private bool is_app_installed (string app_id) {
            if (sxi_installed.has_key (app_id)) return true;
            foreach (var id in installed_app_ids) {
                if (id == app_id) return true;
            }
            return false;
        }

        private void install_app (string app_id, Button? btn) {
            if (sxi_apps.has_key (app_id)) {
                install_sxi (app_id, btn);
                return;
            }
            if (btn != null) {
                btn.label     = _("Installing…");
                btn.sensitive = false;
            }

            var stale = install_log_text.buffer.get_mark ("install-progress");
            if (stale != null) install_log_text.buffer.delete_mark (stale);
            install_log_text.buffer.text = "Starting installation for %s...\n".printf(app_id);
            install_log_expander.visible = true;
            install_log_expander.expanded = true; // Auto-expand to show progress

            install_app_with_logs.begin (app_id, btn);
        }

        private void show_install_progress (string status) {
            var buffer = install_log_text.buffer;
            TextIter end;
            buffer.get_end_iter (out end);
            var mark = buffer.get_mark ("install-progress");
            if (mark != null) {
                TextIter start;
                buffer.get_iter_at_mark (out start, mark);
                buffer.delete (ref start, ref end);
            } else {
                mark = buffer.create_mark ("install-progress", end, true);
            }
            buffer.get_end_iter (out end);
            buffer.insert (ref end, status + "\n", -1);
            install_log_text.scroll_to_mark (buffer.get_insert (), 0.0, true, 0.5, 1.0);
        }

        private void append_install_log (string line) {
            var progress = install_log_text.buffer.get_mark ("install-progress");
            if (progress != null) install_log_text.buffer.delete_mark (progress);
            TextIter iter;
            install_log_text.buffer.get_end_iter (out iter);
            install_log_text.buffer.insert (ref iter, line + "\n", -1);
            var mark = install_log_text.buffer.get_insert ();
            install_log_text.scroll_to_mark (mark, 0.0, true, 0.5, 1.0);
        }

        private static int install_percent (string line) {
            int end = line.last_index_of_char ('%');
            if (end <= 0) return -1;
            int start = end;
            while (start > 0 && line[start - 1].isdigit ()) start--;
            if (start == end) return -1;
            return int.parse (line.substring (start, end - start)).clamp (0, 100);
        }

        private async void install_app_with_logs (string app_id, Button? btn) {
            try {
                var launcher = new SubprocessLauncher (SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_MERGE);
                launcher.set_child_setup (Singularity.BackgroundWork.lower);
                var proc = launcher.spawnv (PackageTool.install_argv (app_id));
                var work = Singularity.BackgroundWork.for_process (int.parse (proc.get_identifier ()));
                if (btn != null) work.follow (btn);

                var stream = proc.get_stdout_pipe ();
                var pending = new StringBuilder ();
                string last = "";
                while (true) {
                    var chunk = yield stream.read_bytes_async (4096);
                    if (chunk.get_size () == 0) break;
                    pending.append_len ((string) chunk.get_data (), (ssize_t) chunk.get_size ());
                    while (true) {
                        int cut = -1;
                        for (int i = 0; i < pending.len; i++) {
                            if (pending.str[i] == '\n' || pending.str[i] == '\r') {
                                cut = i;
                                break;
                            }
                        }
                        if (cut < 0) break;
                        string line = pending.str.substring (0, cut).strip ();
                        pending.erase (0, cut + 1);
                        if (line == "" || line == last) continue;
                        last = line;
                        string? failure = null;
                        string? status = null;
                        int percent = PackageTool.cpak () ? PackageTool.progress_percent (line, out failure, out status) : install_percent (line);
                        if (status != null) show_install_progress (status);
                        if (failure != null) append_install_log (failure);
                        else if (percent >= 0 && btn != null) btn.label = _("Installing… %d%%").printf (percent);
                        else if (percent < 0) append_install_log (line);
                    }
                }
                if (pending.len > 0) append_install_log (pending.str.strip ());

                yield proc.wait_async ();
                work.finish ();
                if (!proc.get_successful ()) {
                    append_install_log (_("The installation did not complete."));
                    if (btn != null) {
                        btn.label     = _("Get");
                        btn.sensitive = true;
                    }
                    return;
                }

                if (btn != null) {
                    btn.label = _("Open");
                    btn.add_css_class ("installed");
                    btn.set_data<bool> ("store-installed", true);
                    btn.sensitive = true;
                }

                // Hide logs on success after a short delay
                GLib.Timeout.add (2000, () => {
                    install_log_expander.visible = false;
                    return GLib.Source.REMOVE;
                });

                // Refresh installed apps list
                refresh_installed_async ();

            } catch (Error e) {
                warning ("Install error: %s", e.message);
                TextIter iter;
                install_log_text.buffer.get_end_iter (out iter);
                install_log_text.buffer.insert (ref iter, "ERROR: " + e.message + "\n", -1);
                if (btn != null) {
                    btn.label     = _("Get");
                    btn.sensitive = true;
                }
            }
        }

        private void launch_app (string app_id) {
            if (sxi_installed.has_key (app_id)) {
                var entry = new GLib.DesktopAppInfo (app_id + ".desktop");
                if (entry == null) {
                    warning ("Launch error: no desktop entry for %s", app_id);
                    return;
                }
                try {
                    entry.launch (null, null);
                } catch (Error e) {
                    warning ("Launch error: %s", e.message);
                }
                return;
            }
            try {
                Process.spawn_async (null, PackageTool.run_argv (app_id), null, SpawnFlags.SEARCH_PATH, null, null);
            } catch (Error e) {
                warning ("Launch error: %s", e.message);
            }
        }

        // ============================================================
        // JSON / util helpers
        // ============================================================

        private AppInfo parse_app (Json.Object? app_obj) {
            var info = new AppInfo ();
            if (app_obj == null) return info;
            info.app_id    = obj_str (app_obj, "app_id");
            if (info.app_id == "") info.app_id = obj_str (app_obj, "id");
            info.name      = obj_str (app_obj, "name");
            if (info.name == "") info.name = info.app_id;
            info.summary   = obj_str (app_obj, "summary");
            info.developer = obj_str (app_obj, "developer_name");
            info.icon_url  = app_obj.has_member ("icon") ?
                app_obj.get_string_member ("icon") : null;
            info.is_installed = is_app_installed (info.app_id);
            if (app_obj.has_member ("categories")) {
                var cats_node = app_obj.get_member ("categories");
                if (cats_node != null && cats_node.get_node_type () == Json.NodeType.ARRAY) {
                    var cats = cats_node.get_array ();
                    if (cats.get_length () > 0) {
                        info.category = cats.get_string_element (0);
                    }
                }
            }
            return info;
        }

        private string obj_str (Json.Object obj, string key) {
            if (!obj.has_member (key)) return "";
            var node = obj.get_member (key);
            if (node == null || node.get_node_type () != Json.NodeType.VALUE) return "";
            return node.get_string () ?? "";
        }

        private string strip_html (string html) {
            try {
                var regex = new Regex ("<[^>]+>");
                string stripped = regex.replace (html, -1, 0, " ");
                regex = new Regex ("\\s+");
                stripped = regex.replace (stripped.strip (), -1, 0, " ");
                return stripped.strip ();
            } catch {
                return html;
            }
        }

        private void clear_box (Box box) {
            var child = box.get_first_child ();
            while (child != null) {
                var next = child.get_next_sibling ();
                box.remove (child);
                child = next;
            }
        }

        private void setup_styles () {
            var provider = new Sit.CssProvider ();
            provider.load_from_data (STORE_CSS.data);
            Sit.StyleContext.add_provider_for_display (
                Gdk.Display.get_default (), provider,
                Sit.STYLE_PROVIDER_PRIORITY_APPLICATION);
            var button_provider = new Sit.CssProvider ();
            button_provider.load_from_string (INSTALL_BUTTON_CSS);
            Sit.StyleContext.add_provider_for_display (
                Gdk.Display.get_default (), button_provider,
                Sit.STYLE_PROVIDER_PRIORITY_USER + 1);
        }

        private const string INSTALL_BUTTON_CSS = """
button.store-install-btn {
    border-radius: 20px;
    padding: 5px 18px;
    background: @accent_color;
    font-weight: 700;
    font-size: 13px;
    min-width: 64px;
}

button.store-install-btn label {
    color: @accent_fg_color;
}

button.store-install-btn:hover {
    background: mix(@accent_color, white, 0.85);
}

button.store-install-btn.installed {
    background: alpha(@text_color, 0.10);
}

button.store-install-btn.installed label {
    color: @window_fg_color;
}
""";

        private const string STORE_CSS = """
/* Store App */
.store-hero-card {
    border-radius: 16px;
    min-height: 160px;
    min-width: 220px;
    padding: 20px 16px 16px 16px;
    background: linear-gradient(160deg, alpha(@accent_color, 0.25), alpha(@accent_color, 0.08));
    border: 1px solid alpha(@accent_color, 0.15);
    transition: background 0.2s ease, border-color 0.2s ease;
}

.store-hero-card:hover {
    background: linear-gradient(160deg, alpha(@accent_color, 0.35), alpha(@accent_color, 0.12));
    border-color: alpha(@accent_color, 0.25);
}

.store-app-card {
    border-radius: 12px;
    background: alpha(@text_color, 0.06);
    border-bottom: 1px solid alpha(@text_color, 0.05);
    padding: 14px 16px;
    margin: 4px 8px;
    transition: background 0.15s ease;
}

.store-app-card:hover {
    background: alpha(@text_color, 0.10);
}

.store-app-icon {
    border-radius: 14px;
}

.store-section-title {
    font-size: 18px;
    font-weight: bold;
    margin: 16px 0 8px 0;
}

/* Store card typography */
.store-app-name {
    font-weight: 700;
    font-size: 15px;
}

.store-app-developer {
    font-size: 11px;
    opacity: 0.5;
}

.store-app-summary {
    font-size: 12px;
    opacity: 0.65;
}

.store-official-badge {
    font-size: 11px;
    font-weight: 600;
    color: @accent_color;
}

/* Store Reviews */
.store-review-card {
    background-color: alpha(@text_color, 0.05);
    border-radius: 12px;
    padding: 12px;
    border: 1px solid alpha(@text_color, 0.08);
}
""";
    }
}
