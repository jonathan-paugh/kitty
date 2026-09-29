#!/usr/bin/env python
# License: GPLv3 Copyright: 2026, Kovid Goyal <kovid at kovidgoyal.net>

from typing import TYPE_CHECKING

from .base import ArgsType, Boss, PayloadGetType, PayloadType, RCOptions, RemoteCommand, ResponseType, Window

if TYPE_CHECKING:
    from kitty.cli_stub import SetFontFamilyRCOptions as CLIOptions


class SetFontFamily(RemoteCommand):
    protocol_spec = __doc__ = '''
    family+/str: The font family to use. An empty string resets to the configured font_family.
    all/bool: Boolean whether to change the font in the current OS window or all OS windows
    '''

    short_desc = 'Set the font family in the active top-level OS window'
    desc = (
        'Sets the font family to the specified family, affecting every tab and split'
        ' in the OS window. An empty family resets to the configured :opt:`font_family`.'
        ' Bold, italic and bold-italic are derived from the new family the same way'
        ' :opt:`font_family` is, unless :opt:`bold_font`, :opt:`italic_font` or'
        ' :opt:`bold_italic_font` is set explicitly, in which case that setting is left'
        ' alone. This does not change the font size. Unlike'
        ' :option:`kitten @ set-font-size --all`, using :option:`--all` here does not'
        ' affect the font family of OS windows created after this command runs.'
    )
    args = RemoteCommand.Args(spec='FONT_FAMILY', count=1, json_field='family')
    options_spec = '''\
--all -a
type=bool-set
By default, the font family is only changed in the active OS window, this option
will cause it to be changed in all OS windows.
'''

    def message_to_kitty(self, global_opts: RCOptions, opts: 'CLIOptions', args: ArgsType) -> PayloadType:
        if not args:
            self.fatal('You must specify a font family')
        return {'family': args[0], 'all': opts.all}

    def response_from_kitty(self, boss: Boss, window: Window | None, payload_get: PayloadGetType) -> ResponseType:
        boss.change_font_family(payload_get('all'), payload_get('family'), window)
        return None


set_font_family = SetFontFamily()
