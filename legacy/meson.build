gnome = import('gnome')
cc    = meson.get_compiler('c')

gtk_dep      = dependency('sit-1')
gee_dep      = dependency('gee-0.8')
soup_dep     = dependency('libsoup-3.0')
json_dep     = dependency('json-glib-1.0')
gio_unix_dep = dependency('gio-unix-2.0')
math_dep     = cc.find_library('m')

libsingularity_dep = dependency('singularity-1.0',
  fallback: ['libsingularity', 'libsingularity_dep']
)

if not meson.is_subproject() and libsingularity_dep.type_name() == 'internal'
  libsingularity_vapi_dir = join_paths(meson.project_build_root(), 'subprojects', 'libsingularity')
  add_project_arguments(['--vapidir=' + libsingularity_vapi_dir], language: 'vala')
endif

subdir('ui')

resources = gnome.compile_resources(
  'singularity-store-resources',
  'resources/dev.sinty.store.gresource.xml',
  source_dir: [join_paths(meson.current_source_dir(), '..', 'data'), meson.current_source_dir(), meson.current_build_dir()],
  dependencies: main_ui
)

sources = files(
  'src/app_info.vala',
  'src/web_catalog.vala',
  'src/sxi_client.vala',
  'src/welcome_dialog.vala',
  'src/icon_loader.vala',
  'src/window.vala',
  'src/app.vala',
  'src/update_badge.vala',
  'src/package_tool.vala',
  'src/search_provider.vala',
  'src/main.vala',
  'src/plugins_page.vala',
  'src/plugin_verify.c',
  'src/plugin_verify.vapi',
)

executable('singularity-store',
  sources + [resources],
  dependencies: [gtk_dep, gee_dep, soup_dep, json_dep, gio_unix_dep, math_dep, libsingularity_dep, meson.get_compiler('c').find_library('hogweed'), meson.get_compiler('vala').find_library('posix')],
  include_directories: include_directories('src'),
  vala_args: ['--pkg=gio-unix-2.0'],
  install: true
)

executable('singularity-store-updates',
  files('src/update_badge.vala', 'src/package_tool.vala', 'src/sxi_client.vala', 'src/update_checker.vala'),
  include_directories: include_directories('src'),
  dependencies: [dependency('gio-2.0'), json_dep, libsingularity_dep, meson.get_compiler('vala').find_library('posix')],
  install: true
)
