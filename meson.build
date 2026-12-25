project('singularity-store', 'c',
  version: '0.1.0',
  meson_version: '>= 0.59.0'
)

i18n = import('i18n')
add_project_arguments('-DGETTEXT_PACKAGE="singularity-store"', language: 'c')
subdir('po')

foundation_binaries = {
  'singularity-store': get_option('foundation_binary'),
  'singularity-store-updates': get_option('foundation_updates_binary'),
}

if get_option('legacy_vala')
  add_languages('vala', native: false)
  subdir('legacy')
else
  foreach program, binary : foundation_binaries
    if binary == ''
      foundationc = find_program('foundationc')
      headers = run_command('pkg-config', '--cflags-only-I', 'gobject-2.0',
        check: true).stdout().strip()
      build_env = environment()
      build_env.prepend('CPATH', headers.replace('-I', '').replace(' ', ':'))
      run_command('foundation', 'package', 'prepare', meson.current_source_dir(), check: true)
      custom_target(program,
        output: program,
        command: [foundationc, 'build', meson.current_source_dir() / program,
                  '--backend', 'llvm', '--native-link', 'sinty-system-core', '-o', '@OUTPUT@'],
        env: build_env,
        build_always_stale: true,
        build_by_default: true,
        install: true,
        install_dir: get_option('bindir')
      )
    else
      install_data(binary,
        rename: program,
        install_mode: 'rwxr-xr-x',
        install_dir: get_option('bindir')
      )
    endif
  endforeach
endif

service_conf = configuration_data()
service_conf.set('bindir', get_option('prefix') / get_option('bindir'))
configure_file(
  input: 'data/dev.sinty.store.service.in',
  output: 'dev.sinty.store.service',
  configuration: service_conf,
  install_dir: get_option('datadir') / 'dbus-1' / 'services'
)
configure_file(
  input: 'data/dev.sinty.store.Updates.service.in',
  output: 'dev.sinty.store.Updates.service',
  configuration: service_conf,
  install_dir: get_option('datadir') / 'dbus-1' / 'services'
)
install_data('data/dev.sinty.store.search-provider.ini',
  rename: 'dev.sinty.store.ini',
  install_dir: get_option('datadir') / 'singularity' / 'search-providers'
)

install_data('data/dev.sinty.store.updates.desktop',
  install_dir: get_option('sysconfdir') / 'xdg' / 'autostart'
)

install_data('data/dev.sinty.store.desktop',
  install_dir: get_option('datadir') / 'applications'
)
install_data('data/dev.sinty.store.gschema.xml',
  install_dir: get_option('datadir') / 'glib-2.0' / 'schemas'
)
install_data('data/app-settings/dev.sinty.store.json',
  install_dir: get_option('datadir') / 'singularity' / 'app-settings'
)
install_data('data/icons/dev.sinty.store.svg',
  install_dir: get_option('datadir') / 'icons' / 'hicolor' / 'scalable' / 'apps'
)

iride = find_program('iride', required: get_option('iride'))
if iride.found()
  custom_target('iride-icon',
    input: 'data/icons/iride/iride.json',
    output: 'dev.sinty.store.iride',
    depend_files: files(
      'data/icons/iride/layers/borsa.svg',
      'data/icons/iride/layers/fori.svg',
      'data/icons/iride/layers/luce.svg',
      'data/icons/iride/layers/manico.svg',
      'data/icons/iride/layers/stelle.svg',
    ),
    command: [iride, 'build', meson.current_source_dir() / 'data' / 'icons' / 'iride', '@OUTPUT@'],
    install: true,
    install_dir: get_option('datadir') / 'icons' / 'hicolor' / 'scalable' / 'apps'
  )
endif

install_subdir('guide/C',
  install_dir: get_option('datadir') / 'singularity' / 'help'
)
