local t = require('test.testutil')
local n = require('test.functional.testnvim')()
local Screen = require('test.functional.ui.screen')
local describe, it, before_each = t.describe, t.it, t.before_each
local eq, matches = t.eq, t.matches
local api, command, feed, exec_lua = n.api, n.command, n.feed, n.exec_lua

local function text(lines)
  api.nvim_buf_set_lines(0, 0, -1, true, lines)
  api.nvim_win_set_cursor(0, { 1, 0 })
end

local function selected()
  return exec_lua([[
    local values = {}
    for _, s in ipairs(vim.api.nvim_helix_get_state(0).selections) do
      values[#values + 1] = table.concat(vim.api.nvim_buf_get_text(0, s[1], s[2], s[3], s[4], {}), '\n')
    end
    return values
  ]])
end

describe('native Helix mode', function()
  before_each(function()
    n.clear()
  end)

  it('keeps Helix extensions above the stable Neovim API', function()
    local info = api.nvim_get_api_info()[2]
    eq(true, info.version.api_prerelease)
    local since = {}
    for _, method in ipairs(info.functions) do
      if method.name:match('^nvim_helix_') then
        since[method.name] = method.since
      end
    end
    local level = info.version.api_level
    eq({
      nvim_helix_apply_edits = level,
      nvim_helix_get_state = level,
      nvim_helix_set_selections = level,
    }, since)
  end)

  it('is opt-in and retains ordinary Vim behavior by default', function()
    eq(false, api.nvim_get_option_value('helix', {}))
    text({ 'one two three' })
    feed('w')
    eq('n', api.nvim_get_mode().mode)
    eq({ 1, 4 }, api.nvim_win_get_cursor(0))
    feed('dw')
    eq('one three', api.nvim_get_current_line())
  end)

  describe('editor integration baseline', function()
    before_each(function()
      text({ 'alpha beta', '  bravo', 'charlie', 'delta', 'echo', 'foxtrot' })
      command('set helix') -- No example configuration or repair mappings.
    end)

    it('provides discoverable defaults without inheriting Vim editing mappings', function()
      for _, key in ipairs({
        '[d',
        ']d',
        '[D',
        ']D',
        'gd',
        'gy',
        'gr',
        'gi',
        'gn',
        'gp',
        '<Space>k',
        '=',
      }) do
        local map = n.fn.maparg(key, 'h', false, true)
        eq(true, type(map.desc) == 'string' and #map.desc > 0)
      end
      command('nnoremap d dd')
      feed('d')
      eq('lpha beta', api.nvim_get_current_line())
      command('set nohelix')
      feed('d')
      eq('  bravo', api.nvim_get_current_line())
    end)

    local function diagnostics()
      exec_lua([[
        local ns = vim.api.nvim_create_namespace('helix.baseline')
        vim.diagnostic.set(ns, 0, {
          {lnum=1,col=2,end_lnum=1,end_col=4,message='first'},
          {lnum=3,col=1,end_lnum=3,end_col=3,message='second'},
          {lnum=5,col=0,end_lnum=5,end_col=2,message='last'},
        })
        vim.diagnostic.config({jump={on_jump=function(d) vim.g.jumped_message=d.message end}})
      ]])
    end

    it(
      'jumps through real diagnostics with counts, boundaries, wrap and configured feedback',
      function()
        diagnostics()
        feed('2]d')
        eq({ 4, 1 }, api.nvim_win_get_cursor(0))
        eq('second', api.nvim_get_var('jumped_message'))
        feed('[d')
        eq({ 2, 2 }, api.nvim_win_get_cursor(0))
        feed('[d')
        eq({ 6, 0 }, api.nvim_win_get_cursor(0))
        feed('[D')
        eq({ 2, 2 }, api.nvim_win_get_cursor(0))
        feed(']D')
        eq({ 6, 0 }, api.nvim_win_get_cursor(0))
        feed(']D')
        eq({ 6, 0 }, api.nvim_win_get_cursor(0))
        exec_lua('vim.diagnostic.config({jump={wrap=false}})')
        feed(']d')
        eq({ 6, 0 }, api.nvim_win_get_cursor(0))
        eq('', exec_lua('return vim.helix.get_state().count'))
        eq({ { 5, 0, 5, 1, false } }, api.nvim_helix_get_state(0).selections)
        feed('j')
        eq({ 6, 0 }, api.nvim_win_get_cursor(0))
      end
    )

    it(
      'handles slow and nonrecursive prefixes safely without executing their last key as an edit',
      function()
        diagnostics()
        command('set timeoutlen=10')
        feed('[')
        eq('[', exec_lua('return vim.helix.get_state().pending'))
        feed('d')
        eq({ 6, 0 }, api.nvim_win_get_cursor(0))
        exec_lua([[vim.keymap.set('h', 'Q', ']d')]])
        feed('Q')
        eq({ 2, 2 }, api.nvim_win_get_cursor(0))
        local before = api.nvim_helix_get_state(0).selections
        feed('[x')
        eq(before, api.nvim_helix_get_state(0).selections)
        feed('3]<Esc>l')
        eq({ 2, 3 }, api.nvim_win_get_cursor(0))
        eq(
          { 'alpha beta', '  bravo', 'charlie', 'delta', 'echo', 'foxtrot' },
          api.nvim_buf_get_lines(0, 0, -1, true)
        )
      end
    )

    it('keeps literal find, replace and surround arguments despite editor defaults', function()
      text({ 'a=d [word] z' })
      feed('f=')
      eq({ 'a=' }, selected())
      feed(';r=')
      eq('a=d [word] z', api.nvim_get_current_line())
      feed('f[;lmi[')
      eq({ 'word' }, selected())
    end)

    it('delegates language actions to Neovim and uses primary-cursor jump semantics', function()
      exec_lua([[
        vim.g.language_actions = {}
        for _, method in ipairs({'definition','declaration','type_definition','references','implementation','hover','rename','code_action'}) do
          vim.lsp.buf[method] = function()
            local actions=vim.g.language_actions
            actions[#actions+1]=method
            vim.g.language_actions=actions
            if method=='definition' then vim.api.nvim_win_set_cursor(0,{4,1}) end
          end
        end
        vim.api.nvim_helix_set_selections(0,{{0,0,0,5,false},{1,2,1,7,true}},2,true)
      ]])
      feed('gd')
      eq({ { 3, 1, 3, 2, false } }, api.nvim_helix_get_state(0).selections)
      feed('gDgygrgi<Space>k<Space>r<Space>a')
      eq({
        'definition',
        'declaration',
        'type_definition',
        'references',
        'implementation',
        'hover',
        'rename',
        'code_action',
      }, api.nvim_get_var('language_actions'))
      eq('', exec_lua('return vim.helix.get_state().pending'))
    end)

    it('formats oriented selections through the native LSP range API', function()
      exec_lua([[
        vim.lsp.buf.format=function(opts) vim.g.format_options=opts end
        vim.api.nvim_helix_set_selections(0,{{0,0,0,5,false},{1,2,1,7,true}},2,true)
      ]])
      local before = api.nvim_helix_get_state(0)
      feed('=')
      eq({
        range = {
          { start = { 1, 0 }, ['end'] = { 1, 5 } },
          { start = { 2, 2 }, ['end'] = { 2, 7 } },
        },
      }, api.nvim_get_var('format_options'))
      eq(before.selections, api.nvim_helix_get_state(0).selections)
      eq(before.primary, api.nvim_helix_get_state(0).primary)
    end)

    it('uses native buffer navigation and leaves no stale counts when changing buffers', function()
      local first = api.nvim_get_current_buf()
      command('enew')
      local second = api.nvim_get_current_buf()
      feed('gp')
      eq(first, api.nvim_get_current_buf())
      feed('gn')
      eq(second, api.nvim_get_current_buf())
      feed('ga')
      eq(first, api.nvim_get_current_buf())
      feed('3gggs')
      eq({ 3, 0 }, api.nvim_win_get_cursor(0))
      feed('ggjjj')
      eq({ 4, 0 }, api.nvim_win_get_cursor(0))
      feed('10000gg')
      eq({ 6, 0 }, api.nvim_win_get_cursor(0))
      feed('2gggs')
      eq({ 2, 2 }, api.nvim_win_get_cursor(0))
    end)

    it('uses the native jumplist when returning from diagnostic jumps', function()
      diagnostics()
      command('clearjumps')
      feed(']d')
      eq({ 2, 2 }, api.nvim_win_get_cursor(0))
      feed('<C-o>')
      eq({ 1, 0 }, api.nvim_win_get_cursor(0))
      feed('<C-i>')
      eq({ 2, 2 }, api.nvim_win_get_cursor(0))
      eq('h', api.nvim_get_mode().mode)
    end)

    it('lets user mappings override defaults across disable, re-enable and setup', function()
      exec_lua([[vim.keymap.set('h', '[d', function() vim.g.custom_diagnostic=true end)]])
      command('set nohelix | set helix')
      exec_lua('vim.helix.setup()')
      feed('[d')
      eq(true, api.nvim_get_var('custom_diagnostic'))
      eq('alpha beta', api.nvim_get_current_line())
    end)

    it('prepares which-key explicitly and preserves user options and unrelated modes', function()
      local result = exec_lua([[
        local util={mapmode=function(m) return m=='i' and 'i' or 'n' end,in_macro=function() return vim.g.in_macro==true end}
        local state={safe=function(change) return false,change end}
        package.loaded['which-key.util'],package.loaded['which-key.state']=util,state
        local options={delay=0,triggers={{'<auto>',mode='nxso'}},spec={{'<Space>f',group='Files'}}}
        local adapted=vim.helix.compat.which_key(options)
        local once=util.mapmode
        vim.helix.compat.which_key(adapted)
        local normal=util.mapmode('n')
        local insert=util.mapmode('i')
        local helix=util.mapmode('hv')
        local safe=state.safe('h:hv')
        local other=state.safe('i:h')
        vim.g.in_macro=true
        local macro=state.safe('h:hv')
        return {adapted.triggers[1].mode,options.triggers[1].mode,adapted.delay,normal,insert,helix,safe,other,macro,util.mapmode==once}
      ]])
      eq({ 'nxsoh', 'nxso', 0, 'n', 'i', 'h', true, false, false, true }, result)
    end)
  end)

  describe('view commands', function()
    before_each(function()
      Screen.new(40, 12)
      command('set laststatus=0 scrolloff=2 sidescrolloff=0 nowrap')
      local lines = {}
      for i = 1, 150 do
        lines[i] = ('line %03d alpha beta'):format(i)
      end
      text(lines)
    end)

    local original = { { 9, 0, 9, 4, false }, { 79, 0, 79, 8, true } }
    local function reset(helix)
      command(helix and 'set helix' or 'set nohelix')
      api.nvim_win_set_cursor(0, { 80, 0 })
      if helix then
        api.nvim_helix_set_selections(0, original, 2, true)
      end
      n.fn.winrestview({ topline = 75, lnum = 80, col = 0 })
      command('redraw')
    end

    it('centers and aligns using native view geometry without changing selections', function()
      for _, keys in ipairs({ 'zz', 'zc', 'zt', 'zb' }) do
        reset(false)
        feed(keys == 'zc' and 'zz' or keys)
        local expected = n.fn.winsaveview()
        reset(true)
        feed(keys)
        eq(expected, n.fn.winsaveview())
        local state = api.nvim_helix_get_state(0)
        eq(original, state.selections)
        eq(2, state.primary)
        eq(true, state.extending)
        eq('', exec_lua('return vim.helix.get_state().pending'))
      end
    end)

    it('uses native centering for wrapped lines and folds in a split window', function()
      command('vsplit | set wrap foldmethod=manual')
      api.nvim_buf_set_lines(
        0,
        0,
        -1,
        true,
        vim.tbl_map(function(i)
          return ('line %03d '):format(i) .. string.rep('wide ', 12)
        end, vim.fn.range(1, 150))
      )
      command('70,78fold')
      reset(false)
      feed('zz')
      local expected = n.fn.winsaveview()
      reset(true)
      feed('4zz') -- Alignment counts do not become a Vim line-number jump.
      eq(expected, n.fn.winsaveview())
      eq(original, api.nvim_helix_get_state(0).selections)
    end)

    it('scrolls and pages with native cursor clamping, retaining secondary selections', function()
      for _, keys in ipairs({
        { '3zj', '3<C-e>' },
        { '3zk', '3<C-y>' },
        { 'z<Down>', '<C-e>' },
        { 'z<Up>', '<C-y>' },
        { '<C-f>', '<C-f>' },
        { '<PageUp>', '<PageUp>' },
        { 'z<C-d>', '<C-d>' },
        { 'z<C-u>', '<C-u>' },
      }) do
        reset(false)
        feed(keys[2])
        local expected, cursor = n.fn.winsaveview(), api.nvim_win_get_cursor(0)
        reset(true)
        feed(keys[1])
        eq(expected, n.fn.winsaveview())
        eq(cursor, api.nvim_win_get_cursor(0))
        local state = api.nvim_helix_get_state(0)
        eq(2, #state.selections)
        eq(original[1], state.selections[1])
        eq(2, state.primary)
        eq(true, state.extending)
        if cursor[1] == 80 then
          eq(original[2], state.selections[2])
        else
          eq({ cursor[1] - 1, cursor[2], cursor[1] - 1, cursor[2] + 1, false }, state.selections[2])
        end
      end
    end)

    it('keeps sticky view mode until Escape and treats command arguments literally', function()
      reset(true)
      exec_lua([[vim.keymap.set('h', 'j', function() vim.g.unexpected_view_mapping = 1 end)]])
      feed('Zjj')
      eq(77, n.fn.winsaveview().topline)
      eq('Z', exec_lua('return vim.helix.get_state().pending'))
      eq(0, n.fn.exists('g:unexpected_view_mapping'))
      feed('<Esc>')
      eq('', exec_lua('return vim.helix.get_state().pending'))
      eq(true, api.nvim_helix_get_state(0).extending)
      feed('j')
      eq(1, api.nvim_get_var('unexpected_view_mapping'))
    end)

    it('cancels incomplete and unknown view commands without editing', function()
      reset(true)
      local tick = api.nvim_buf_get_changedtick(0)
      feed('3z<Esc>zd')
      eq(tick, api.nvim_buf_get_changedtick(0))
      eq(original, api.nvim_helix_get_state(0).selections)
      eq('', exec_lua('return vim.helix.get_state().pending'))
      eq('', exec_lua('return vim.helix.get_state().count'))
      feed('z')
      command('vnew')
      feed('iother<Esc>')
      eq('other', api.nvim_get_current_line())
    end)

    it('reorders and merges a scrolled primary that meets another selection', function()
      reset(false)
      feed('70<C-y>')
      local row = api.nvim_win_get_cursor(0)[1] - 1
      reset(true)
      api.nvim_helix_set_selections(
        0,
        { { row, 0, row, 4, true }, { 79, 0, 79, 4, false } },
        2,
        false
      )
      feed('70zk')
      local state = api.nvim_helix_get_state(0)
      eq(1, #state.selections)
      eq({ 'line' }, selected())
      eq(1, state.primary)
    end)

    it('does not restore stale selections after a native command changes the buffer', function()
      reset(true)
      exec_lua([[
        vim.api.nvim_create_autocmd('ModeChanged', {
          once = true,
          callback = function()
            vim.api.nvim_buf_set_lines(0, 0, -1, true, { 'changed' })
          end,
        })
      ]])
      feed('zz')
      eq({ 'changed' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq('', api.nvim_get_vvar('errmsg'))
    end)
  end)

  for _, multigrid in ipairs({ false, true }) do
    describe('mouse (multigrid=' .. tostring(multigrid) .. ')', function()
      before_each(function()
        Screen.new(40, 10, { ext_multigrid = multigrid })
        command('set mouse=a mousemodel=extend laststatus=0 scrolloff=0 sidescrolloff=0 nowrap')
        command('set mousescroll=ver:2,hor:4')
      end)

      local function mouse(button, action, row, col, modifiers)
        api.nvim_input_mouse(button, action, modifiers or '', 0, row, col)
        n.poke_eventloop()
      end

      it('moves the selection to a clicked character and cancels pending commands', function()
        text({ 'one two', 'three four' })
        command('set helix')
        api.nvim_helix_set_selections(0, { { 0, 0, 0, 3, false }, { 1, 0, 1, 5, true } }, 1, true)
        feed('mi')
        mouse('left', 'press', 1, 6)
        mouse('left', 'release', 1, 6)
        eq({ 2, 6 }, api.nvim_win_get_cursor(0))
        eq({ 'f' }, selected())
        eq('', exec_lua('return vim.helix.get_state().pending'))
        feed('cX<Esc>')
        eq({ 'one two', 'three Xour' }, api.nvim_buf_get_lines(0, 0, -1, true))
        feed('u')
        eq({ 'one two', 'three four' }, api.nvim_buf_get_lines(0, 0, -1, true))
      end)

      it('handles terminal mouse keys and clicking the existing primary', function()
        text({ 'one two', 'three four' })
        command('set helix')
        api.nvim_helix_set_selections(0, { { 0, 0, 0, 3, true }, { 1, 0, 1, 5, false } }, 1, false)
        feed('<LeftMouse><0,0><LeftRelease><0,0>')
        eq({ 'o' }, selected())
        feed('<LeftMouse><6,1><LeftRelease><6,1>')
        eq({ 'f' }, selected())
      end)

      it('scrolls vertically without losing other selections or snapping the view back', function()
        local lines = {}
        for i = 1, 30 do
          lines[i] = ('line %02d'):format(i)
        end
        text(lines)
        command('set helix')
        local original = { { 4, 0, 4, 4, true }, { 24, 0, 24, 4, false } }
        api.nvim_helix_set_selections(0, original, 1, false)
        mouse('wheel', 'down', 0, 0)
        eq(3, n.fn.winsaveview().topline)
        eq(original, api.nvim_helix_get_state(0).selections)
        mouse('wheel', 'up', 0, 0)
        eq(1, n.fn.winsaveview().topline)
        for _ = 1, 5 do
          mouse('wheel', 'down', 0, 0)
        end
        eq(11, n.fn.winsaveview().topline)
        local state = api.nvim_helix_get_state(0)
        eq(2, #state.selections)
        eq(original[2], state.selections[2])
        eq(api.nvim_win_get_cursor(0)[1] - 1, state.selections[state.primary][1])
        eq('h', api.nvim_get_mode().mode)
      end)

      it('scrolls horizontally through the native wheel handler', function()
        text({ string.rep('word ', 30) })
        command('set helix')
        mouse('wheel', 'right', 0, 0)
        eq(4, n.fn.winsaveview().leftcol)
        mouse('wheel', 'left', 0, 0)
        eq(0, n.fn.winsaveview().leftcol)
      end)

      it('returns a dragged selection to Helix editing on release', function()
        text({ 'one two three' })
        command('set helix')
        mouse('left', 'press', 0, 4)
        mouse('left', 'drag', 0, 6)
        eq({ 1, 6 }, api.nvim_win_get_cursor(0))
        eq('v', api.nvim_get_mode().mode)
        mouse('left', 'release', 0, 6)
        eq('h', api.nvim_get_mode().mode)
        eq({ 'two' }, selected())
        feed('cX<Esc>')
        eq('one X three', api.nvim_get_current_line())
        feed('u')
        eq('one two three', api.nvim_get_current_line())
        eq({ 'two' }, selected())
      end)

      it('keeps native reverse and exclusive drag boundaries with Unicode', function()
        text({ 'one été three' })
        command('set helix selection=inclusive')
        mouse('left', 'press', 0, 6)
        mouse('left', 'drag', 0, 4)
        mouse('left', 'release', 0, 4)
        eq({ 'été' }, selected())
        eq(true, api.nvim_helix_get_state(0).selections[1][5])
        command('set selection=exclusive')
        mouse('left', 'press', 0, 4)
        mouse('left', 'drag', 0, 7)
        mouse('left', 'release', 0, 7)
        eq({ 'été' }, selected())
      end)

      it('allows a mode-change callback to wipe the dragged buffer on release', function()
        text({ 'one two three' })
        command('set helix')
        local buffer = api.nvim_get_current_buf()
        exec_lua([[
          vim.api.nvim_create_autocmd('ModeChanged', {
            pattern = 'v:n', once = true,
            callback = function() vim.cmd('bwipeout!') end,
          })
        ]])
        mouse('left', 'press', 0, 4)
        mouse('left', 'drag', 0, 6)
        mouse('left', 'release', 0, 6)
        eq(false, api.nvim_buf_is_valid(buffer))
        eq({ '' }, api.nvim_buf_get_lines(0, 0, -1, true))
        eq('h', api.nvim_get_mode().mode)
        feed('iX<Esc>')
        eq('X', api.nvim_get_current_line())
      end)

      it('adopts double-clicked words and triple-clicked lines on release', function()
        text({ 'one two three', 'four five' })
        command('set helix mousetime=10000')
        mouse('left', 'press', 0, 5)
        mouse('left', 'release', 0, 5)
        mouse('left', 'press', 0, 5)
        mouse('left', 'release', 0, 5)
        eq({ 'two' }, selected())
        eq('h', api.nvim_get_mode().mode)
        mouse('left', 'press', 0, 5)
        mouse('left', 'release', 0, 5)
        eq({ 'one two three\n' }, selected())
        eq('h', api.nvim_get_mode().mode)
      end)

      it(
        'scrolls an inactive window and clicks into it without changing the other selection',
        function()
          local lines = {}
          for i = 1, 30 do
            lines[i] = ('line %02d'):format(i)
          end
          text(lines)
          command('set helix')
          local right = api.nvim_get_current_win()
          local original = { { 4, 0, 4, 4, true }, { 24, 0, 24, 4, false } }
          api.nvim_helix_set_selections(right, original, 1, false)
          command('leftabove vsplit')
          local left = api.nvim_get_current_win()
          api.nvim_helix_set_selections(left, original, 1, false)
          api.nvim_set_current_win(right)
          mouse('wheel', 'down', 0, 0)
          eq(right, api.nvim_get_current_win())
          eq(original, api.nvim_helix_get_state(right).selections)
          eq(original, api.nvim_helix_get_state(left).selections)
          eq(3, exec_lua('return vim.api.nvim_win_call(..., vim.fn.winsaveview).topline', left))
          mouse('left', 'press', 0, 2)
          mouse('left', 'release', 0, 2)
          eq(left, api.nvim_get_current_win())
          eq({ { 2, 2, 2, 3, false } }, api.nvim_helix_get_state(left).selections)
          eq(original, api.nvim_helix_get_state(right).selections)
        end
      )

      it('honors Helix mouse mappings before native defaults', function()
        text({ 'one two' })
        command('set helix')
        exec_lua([[vim.keymap.set('h', '<LeftMouse>', function() vim.g.clicked = true end)]])
        mouse('left', 'press', 0, 5)
        eq(true, api.nvim_get_var('clicked'))
        eq({ 1, 0 }, api.nvim_win_get_cursor(0))
      end)

      it('leaves native Insert mouse movement usable with multiple cursors', function()
        text({ 'one two', 'three four' })
        command('set helix')
        api.nvim_helix_set_selections(0, { { 0, 0, 0, 3, false }, { 1, 0, 1, 5, false } }, 1, false)
        feed('iX')
        mouse('left', 'press', 0, 5)
        mouse('left', 'release', 0, 5)
        eq('i', api.nvim_get_mode().mode)
        feed('Y<Esc>')
        eq('h', api.nvim_get_mode().mode)
        eq(2, #api.nvim_helix_get_state(0).selections)
        -- Native Insert clicks reposition the primary only; typing still uses both cursors.
        eq({ 'Xone Ytwo', 'XYthree four' }, api.nvim_buf_get_lines(0, 0, -1, true))
      end)
    end)
  end

  it('opens indented lines using native o and O at every cursor', function()
    text({ '  one', '    two' })
    command('set helix autoindent expandtab shiftwidth=2')
    local original = { { 0, 2, 0, 5, false }, { 1, 4, 1, 7, true } }
    api.nvim_helix_set_selections(0, original, 2, false)
    feed('oX<Esc>')
    eq({ '  one', '  X', '    two', '    X' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq({ 'X', 'X' }, selected())
    eq(2, api.nvim_helix_get_state(0).primary)
    feed('u')
    eq({ '  one', '    two' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq(original, api.nvim_helix_get_state(0).selections)
    feed('OY<Esc>')
    eq({ '  Y', '  one', '    Y', '    two' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq({ 'Y', 'Y' }, selected())
    feed('u')
    eq({ '  one', '    two' }, api.nvim_buf_get_lines(0, 0, -1, true))
  end)

  it('uses native I and A to insert before indentation and after lines', function()
    text({ '  one', '    two' })
    command('set helix')
    api.nvim_helix_set_selections(0, { { 0, 3, 0, 4, false }, { 1, 5, 1, 6, false } }, 1, false)
    feed('IX<Esc>')
    eq({ '  Xone', '    Xtwo' }, api.nvim_buf_get_lines(0, 0, -1, true))
    feed('AY<Esc>')
    eq({ '  XoneY', '    XtwoY' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq({ 'Y', 'Y' }, selected())
  end)

  it(
    'indents selected lines once with native options and retains selections through undo',
    function()
      text({ 'one two', 'three', 'four', 'five' })
      command('set helix expandtab shiftwidth=2')
      local original = {
        { 0, 0, 0, 3, false },
        { 0, 4, 0, 7, true },
        { 2, 0, 3, 0, true },
      }
      api.nvim_helix_set_selections(0, original, 2, true)
      feed('>')
      eq({ '  one two', 'three', '  four', 'five' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq({ 'one', 'two', 'four\n' }, selected())
      eq(2, api.nvim_helix_get_state(0).primary)
      eq('h', api.nvim_get_mode().mode)
      feed('u')
      eq({ 'one two', 'three', 'four', 'five' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq(original, api.nvim_helix_get_state(0).selections)
      feed('2>')
      eq({ '    one two', 'three', '    four', 'five' }, api.nvim_buf_get_lines(0, 0, -1, true))
      feed('<lt>')
      eq({ '  one two', 'three', '  four', 'five' }, api.nvim_buf_get_lines(0, 0, -1, true))
      feed('u')
      eq({ '    one two', 'three', '    four', 'five' }, api.nvim_buf_get_lines(0, 0, -1, true))
    end
  )

  it(
    'joins selected lines through native whitespace rules and restores ranges with undo',
    function()
      text({ 'hello', '  world', 'next' })
      command('set helix nojoinspaces')
      local original = { { 0, 0, 1, 7, true } }
      api.nvim_helix_set_selections(0, original, 1, false)
      feed('J')
      eq({ 'hello world', 'next' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq({ 'hello world' }, selected())
      eq(true, api.nvim_helix_get_state(0).selections[1][5])
      feed('u')
      eq({ 'hello', '  world', 'next' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq(original, api.nvim_helix_get_state(0).selections)
    end
  )

  it('joins disjoint cursor lines once each and undoes the whole operation', function()
    text({ 'one', 'two', 'three', 'four' })
    command('set helix nojoinspaces')
    local original = { { 0, 0, 0, 3, false }, { 2, 0, 2, 5, true } }
    api.nvim_helix_set_selections(0, original, 2, false)
    feed('J')
    eq({ 'one two', 'three four' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq({ 'one', 'three' }, selected())
    eq(2, api.nvim_helix_get_state(0).primary)
    feed('u')
    eq({ 'one', 'two', 'three', 'four' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq(original, api.nvim_helix_get_state(0).selections)
    api.nvim_win_set_cursor(0, { 4, 0 })
    local tick = api.nvim_buf_get_changedtick(0)
    feed('J')
    eq(tick, api.nvim_buf_get_changedtick(0))
  end)

  it('uses upstream cursor contexts during insertion and returns ownership after Escape', function()
    text({ 'one', 'two' })
    command('set helix')
    feed('CiX')
    eq(
      1,
      exec_lua([[
      local ns = vim.api.nvim_create_namespace('nvim.multicursor')
      return #vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})
    ]])
    )
    feed('<Esc>')
    eq({ 'Xone', 'Xtwo' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq({ 'X', 'X' }, selected())
    eq(
      0,
      exec_lua([[
      local ns = vim.api.nvim_create_namespace('nvim.multicursor')
      return #vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})
    ]])
    )
    feed('u')
    eq({ 'one', 'two' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq({ 'o', 't' }, selected())
  end)

  it(
    'completes changes inside differently sized surrounds on the same line at every cursor',
    function()
      text({ '(a) (longer)' })
      command('set helix completeopt=menu,menuone,noselect')
      api.nvim_helix_set_selections(0, { { 0, 1, 0, 2, false }, { 0, 7, 0, 8, true } }, 2, false)
      feed('mimche')
      exec_lua([[vim.fn.complete(vim.fn.col('.') - 2, {'hello', 'help'})]])
      feed('<C-n><C-y><Esc>')
      eq('(hello) (hello)', api.nvim_get_current_line())
      eq(2, #api.nvim_helix_get_state(0).selections)
      eq(2, api.nvim_helix_get_state(0).primary)
      feed('u')
      eq('(a) (longer)', api.nvim_get_current_line())
      eq({ 'a', 'longer' }, selected())
      feed('U')
      eq('(hello) (hello)', api.nvim_get_current_line())
    end
  )

  it('accepts a built-in LSP completion at every compatible selection', function()
    t.finally(function()
      exec_lua([[
        for _, client in ipairs(vim.lsp.get_clients({name='helix-completion'})) do
          client:stop(true)
        end
      ]])
      t.retry(100, 3000, function()
        eq(0, exec_lua([[return #vim.lsp.get_clients({name='helix-completion'})]]))
      end)
    end)
    text({ '(a) (longer)' })
    command('set helix completeopt=menu,menuone,noselect')
    exec_lua([[
      vim.lsp.start({
        name = 'helix-completion', root_dir = vim.uv.cwd(),
        cmd = function(dispatchers)
          local closed = false
          local function close()
            if not closed then
              closed = true
              dispatchers.on_exit(0, 0)
            end
          end
          return {
            request = function(method, _, callback)
              if method == 'initialize' then
                callback(nil, {capabilities={completionProvider={}, textDocumentSync=1}})
              elseif method == 'textDocument/completion' then
                callback(nil, {{label='hello'}, {label='help'}})
              else
                callback(nil, nil)
              end
              return true, 1
            end,
            notify = function(method)
              if method == 'exit' then close() end
              return true
            end,
            is_closing = function() return closed end,
            terminate = close,
          }
        end,
        on_attach = function(client, buf)
          vim.lsp.completion.enable(true, client.id, buf, {autotrigger=false})
          vim.g.helix_lsp_attached = true
        end,
      })
    ]])
    t.retry(100, 3000, function()
      eq(true, exec_lua('return vim.g.helix_lsp_attached'))
    end)
    api.nvim_helix_set_selections(0, { { 0, 1, 0, 2, false }, { 0, 7, 0, 8, true } }, 2, false)
    feed('mimche')
    exec_lua('vim.lsp.completion.get()')
    t.retry(100, 3000, function()
      eq(1, n.fn.pumvisible())
    end)
    feed('<C-n><C-y><Esc>')
    eq('(hello) (hello)', api.nvim_get_current_line())
    eq({ 'o', 'o' }, selected())
    eq(2, api.nvim_helix_get_state(0).primary)
    feed('u')
    eq('(a) (longer)', api.nvim_get_current_line())
    eq({ 'a', 'longer' }, selected())
  end)

  it('resolves externally moved selections before native line insertion', function()
    text({ '  one', '    two' })
    command('set helix autoindent expandtab shiftwidth=2')
    api.nvim_helix_set_selections(0, { { 0, 2, 0, 5, false }, { 1, 4, 1, 7, false } }, 2, false)
    api.nvim_buf_set_lines(0, 0, 0, true, { 'prefix' })
    feed('oX<Esc>')
    eq({ 'prefix', '  one', '  X', '    two', '    X' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq({ 'X', 'X' }, selected())
  end)

  it(
    'rejects replacing selections during native insertion without losing the active cursors',
    function()
      text({ 'one', 'two' })
      command('set helix')
      feed('CiX')
      local ok, err = pcall(api.nvim_helix_set_selections, 0, { { 0, 0, 0, 1, false } }, 1, false)
      eq(false, ok)
      matches('Cannot replace Helix selections during native insertion', err)
      feed('Y<Esc>')
      eq({ 'XYone', 'XYtwo' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq({ 'Y', 'Y' }, selected())
      feed('u')
      eq({ 'one', 'two' }, api.nvim_buf_get_lines(0, 0, -1, true))
    end
  )

  it('returns native insertion contexts to their original buffer after a buffer switch', function()
    text({ 'one', 'two' })
    command('set helix hidden')
    local original = api.nvim_get_current_buf()
    local other = api.nvim_create_buf(true, false)
    feed('CiX')
    api.nvim_set_current_buf(other)
    feed('<Esc>')
    api.nvim_set_current_buf(original)
    eq({ 'Xone', 'Xtwo' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq(2, #api.nvim_helix_get_state(0).selections)
    eq({ 'X', 'X' }, selected())
    feed('l')
    eq(2, #api.nvim_helix_get_state(0).selections)
  end)

  it('retains the originating window selections when insertion ends in another window', function()
    text({ 'one', 'two' })
    command('set helix')
    local other = api.nvim_get_current_win()
    command('vsplit')
    local original = api.nvim_get_current_win()
    feed('CiX')
    api.nvim_set_current_win(other)
    feed('<Esc>')
    eq({ 'Xone', 'Xtwo' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq(2, #api.nvim_helix_get_state(original).selections)
    api.nvim_set_current_win(original)
    eq({ 'X', 'X' }, selected())
    feed('l')
    eq(2, #api.nvim_helix_get_state(0).selections)
  end)

  it('reports a real mode and isolates normal-mode mappings', function()
    text({ 'one two three' })
    command('nnoremap w dd')
    command('set helix')
    eq('h', api.nvim_get_mode().mode)
    eq('', n.fn.maparg('w', 'h'))
    feed('w')
    eq({ 'one ' }, selected())
    eq('one two three', api.nvim_get_current_line())
  end)

  it('advances repeated w through spaces, punctuation, lines and EOF', function()
    text({ 'one two three' })
    command('set helix')
    feed('w')
    eq({ 'one ' }, selected())
    feed('w')
    eq({ 'two ' }, selected())
    feed('w')
    eq({ 'three' }, selected())
    feed('www')
    eq({ 'three' }, selected())
    text({ 'one,  two', 'three' })
    feed('w')
    eq({ 'one' }, selected())
    feed('w')
    eq({ ',  ' }, selected())
    feed('w')
    eq({ 'two' }, selected())
    feed('w')
    eq({ 'three' }, selected())
  end)

  it('selects the closest surround with mim and arbitrary delimiters with ma/', function()
    text({ 'outer([hello])' })
    command('set helix')
    api.nvim_win_set_cursor(0, { 1, 8 })
    feed('mim')
    eq({ 'hello' }, selected())
    feed('mam')
    eq({ '[hello]' }, selected())
    text({ 'let r = /abc/;' })
    api.nvim_win_set_cursor(0, { 1, 10 })
    feed('ma/')
    eq({ '/abc/' }, selected())
  end)

  it('does not retain the previous word first character when moving backward', function()
    text({ 'helos sadf saf d' })
    command('set helix')
    api.nvim_helix_set_selections(0, { { 0, 11, 0, 14, true } }, 1, false)
    eq({ 'saf' }, selected())
    eq({ 1, 11 }, api.nvim_win_get_cursor(0))
    feed('b')
    eq({ 'sadf ' }, selected())
    eq({ { 0, 6, 0, 11, true } }, api.nvim_helix_get_state(0).selections)
    eq({ 1, 6 }, api.nvim_win_get_cursor(0))
    feed('cX<Esc>')
    eq('helos Xsaf d', api.nvim_get_current_line())
    feed('u')
    eq('helos sadf saf d', api.nvim_get_current_line())
    eq({ 'sadf ' }, selected())
    feed('b')
    eq({ 'helos ' }, selected())
    feed('bb')
    eq({ 'helos ' }, selected())
  end)

  it('does not retain the previous word last character when moving to word ends', function()
    text({ 'one two three' })
    command('set helix')
    feed('e')
    eq({ 'one' }, selected())
    feed('e')
    eq({ ' two' }, selected())
    feed('e')
    eq({ ' three' }, selected())
    feed('eee')
    eq({ ' three' }, selected())
  end)

  it('clears the previous word first character on screen when moving backward', function()
    local screen = Screen.new(32, 5)
    text({ 'helos sadf saf d' })
    command('set helix noshowmode')
    feed('wwwbb')
    screen:expect([[
      helos {17:^sadf }saf d                |
      {1:~                               }|*3
                                      |
    ]])
    feed('b')
    screen:expect([[
      {17:^helos }sadf saf d                |
      {1:~                               }|*3
                                      |
    ]])
  end)

  it('replaces word selections when changing direction in normal mode', function()
    text({ 'one two three four' })
    command('set helix')
    for _, step in ipairs({
      { 'w', 'one ', false },
      { 'w', 'two ', false },
      { 'b', 'two ', true },
      { 'b', 'one ', true },
      { 'w', 'one ', false },
      { 'e', ' two', false },
      { 'e', ' three', false },
      { 'b', 'three', true },
      { 'b', 'two ', true },
    }) do
      feed(step[1])
      eq('h', api.nvim_get_mode().mode)
      eq({ step[2] }, selected())
      eq(step[3], api.nvim_helix_get_state(0).selections[1][5])
    end
  end)

  it('applies word counts to the final motion and preserves ranges at file boundaries', function()
    text({ 'one two three four' })
    command('set helix')
    feed('3w')
    eq({ 'three ' }, selected())
    api.nvim_win_set_cursor(0, { 1, 14 })
    feed('3b')
    eq({ 'one ' }, selected())
    feed('99b')
    eq({ 'one ' }, selected())
    api.nvim_win_set_cursor(0, { 1, 0 })
    feed('3e')
    eq({ ' three' }, selected())
    feed('99e')
    eq({ ' four' }, selected())
    feed('e')
    eq({ ' four' }, selected())
  end)

  it('keeps the fixed anchor only when explicitly extending word selections', function()
    text({ 'one two three four' })
    command('set helix')
    feed('v3w')
    eq('hv', api.nvim_get_mode().mode)
    eq({ 'one two three ' }, selected())
    api.nvim_win_set_cursor(0, { 1, 14 })
    feed('v3b')
    eq('hv', api.nvim_get_mode().mode)
    eq({ 'one two three f' }, selected())
  end)

  it('replaces punctuation and WORD selections without retaining boundary characters', function()
    text({ 'ab.cd ef' })
    command('set helix')
    for _, value in ipairs({ 'ab', '.', 'cd', ' ef' }) do
      feed('e')
      eq({ value }, selected())
    end
    for _, value in ipairs({ 'ef', 'cd ', '.', 'ab' }) do
      feed('b')
      eq({ value }, selected())
    end
    text({ 'one-two three/four five' })
    for _, value in ipairs({ 'one-two ', 'three/four ' }) do
      feed('W')
      eq({ value }, selected())
    end
    for _, value in ipairs({ 'three/four ', 'one-two ' }) do
      feed('B')
      eq({ value }, selected())
    end
    for _, value in ipairs({ 'one-two', ' three/four', ' five' }) do
      feed('E')
      eq({ value }, selected())
    end
  end)

  it('keeps Unicode graphemes outside the next word selection', function()
    text({ 'été bleu 👩‍💻 fin' })
    command('set helix')
    feed('wwww')
    for _, value in ipairs({ 'fin', '👩‍💻 ', 'bleu ', 'été ' }) do
      feed('b')
      eq({ value }, selected())
    end
    for _, value in ipairs({ 'été', ' bleu', ' 👩‍💻', ' fin' }) do
      feed('e')
      eq({ value }, selected())
    end
  end)

  it('keeps word motion ranges on destination lines across indentation and blank lines', function()
    text({ 'one', '  two', '', 'three' })
    command('set helix')
    api.nvim_win_set_cursor(0, { 4, 0 })
    for _, value in ipairs({ 'two', '  ', 'one' }) do
      feed('b')
      eq({ value }, selected())
    end
    for _, value in ipairs({ 'one', '  two', 'three' }) do
      feed('e')
      eq({ value }, selected())
    end
  end)

  it('changes backward word selections at every cursor without consuming the next word', function()
    text({ 'one two three', 'four five six' })
    command('set helix')
    api.nvim_helix_set_selections(0, { { 0, 8, 0, 9, false }, { 1, 10, 1, 11, false } }, 2, false)
    feed('b')
    eq({ 'two ', 'five ' }, selected())
    eq(2, api.nvim_helix_get_state(0).primary)
    feed('cX<Esc>')
    eq({ 'one Xthree', 'four Xsix' }, api.nvim_buf_get_lines(0, 0, -1, true))
    feed('u')
    eq({ 'one two three', 'four five six' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq({ 'two ', 'five ' }, selected())
    eq(2, api.nvim_helix_get_state(0).primary)
  end)

  it('clears the previous word last character on screen when moving forward', function()
    local screen = Screen.new(32, 5)
    text({ 'one two three' })
    command('set helix noshowmode')
    feed('ee')
    screen:expect([[
      one{17: tw^o} three                   |
      {1:~                               }|*3
                                      |
    ]])
  end)

  it('keeps word motions valid on empty buffers and single graphemes', function()
    command('set helix')
    for _, value in ipairs({ '', 'a', '👩‍💻' }) do
      text({ value })
      for _, key in ipairs({ 'w', 'b', 'e', 'W', 'B', 'E' }) do
        feed(key)
        eq({ value }, selected())
        eq({ 1, 0 }, api.nvim_win_get_cursor(0))
      end
    end
  end)

  it('changes text through native Insert mode and restores selections with undo', function()
    text({ 'outer([hello])' })
    command('set helix')
    api.nvim_win_set_cursor(0, { 1, 8 })
    feed('mimcworld<Esc>')
    eq('outer([world])', api.nvim_get_current_line())
    eq('h', api.nvim_get_mode().mode)
    feed('u')
    eq('outer([hello])', api.nvim_get_current_line())
    eq({ 'hello' }, selected())
    feed('U')
    eq('outer([world])', api.nvim_get_current_line())
    eq({ 'd' }, selected())
  end)

  it('edits multiple selections and restores text and selection identity together', function()
    text({ 'one', 'two' })
    command('set helix')
    api.nvim_helix_set_selections(0, { { 0, 0, 0, 3, false }, { 1, 0, 1, 3, true } }, 2, false)
    feed('cXY<Esc>')
    eq({ 'XY', 'XY' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq(2, api.nvim_helix_get_state(0).primary)
    feed('u')
    eq({ 'one', 'two' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq({ 'one', 'two' }, selected())
    eq(true, api.nvim_helix_get_state(0).selections[2][5])
    feed('U')
    eq({ 'XY', 'XY' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq({ 'Y', 'Y' }, selected())
  end)

  it('adds cursors with C, selects lines with x, and types at every cursor', function()
    text({ 'one', 'two', 'three' })
    command('set helix')
    feed('CCx')
    eq(3, #api.nvim_helix_get_state(0).selections)
    feed('cZ<Esc>')
    -- Deleting adjacent ranges coalesces identical insertion gaps.
    eq('Z', table.concat(api.nvim_buf_get_lines(0, 0, -1, true), '\n'))
    feed('u')
    eq({ 'one', 'two', 'three' }, api.nvim_buf_get_lines(0, 0, -1, true))
  end)

  it('keeps actual Insert events, cursor placement and insert mappings', function()
    text({ '' })
    exec_lua([[
      _G.helix_events = {}
      vim.api.nvim_create_autocmd({'InsertEnter', 'InsertLeave'}, {
        callback = function(ev) table.insert(_G.helix_events, ev.event) end,
      })
      vim.keymap.set('i', '<F3>', 'hello')
      vim.o.helix = true
    ]])
    feed('iY')
    eq('i', api.nvim_get_mode().mode)
    eq({ 1, 1 }, api.nvim_win_get_cursor(0))
    feed('<F3><Esc>')
    eq('Yhello', api.nvim_get_current_line())
    eq({ 'InsertEnter', 'InsertLeave' }, exec_lua('return _G.helix_events'))
  end)

  it('supports a configurable h mapping and native mode extension', function()
    text({ '(hello)' })
    exec_lua([[
      vim.o.helix = true
      _G.helix_mapping_modes = {}
      vim.keymap.set('h', 'Q', function()
        table.insert(_G.helix_mapping_modes, vim.fn.mode(1))
        vim.helix.textobject('m')
      end)
      vim.keymap.set('h', '<F4>', '<Cmd>lua table.insert(_G.helix_mapping_modes, vim.fn.mode(1))<CR>')
      vim.keymap.set('h', '<F5>', function()
        vim.cmd('normal! v')
        table.insert(_G.helix_mapping_modes, vim.fn.mode(1))
      end)
    ]])
    api.nvim_win_set_cursor(0, { 1, 3 })
    feed('Q')
    eq({ 'hello' }, selected())
    eq('h', api.nvim_get_keymap('h')[1].mode)
    feed(';vl')
    eq('hv', api.nvim_get_mode().mode)
    feed('<F4>')
    eq({ 'h', 'hv' }, exec_lua('return _G.helix_mapping_modes'))
    feed('<Esc>')
    eq('h', api.nvim_get_mode().mode)
    feed('<F5>')
    eq('v', api.nvim_get_mode().mode)
    eq({ 'h', 'hv', 'v' }, exec_lua('return _G.helix_mapping_modes'))
    feed('<Esc>')
    eq('h', api.nvim_get_mode().mode)
  end)

  it('validates an entire edit request before changing text', function()
    text({ 'abc def' })
    command('set helix')
    local err = t.pcall_err(api.nvim_helix_apply_edits, {
      { 0, 0, 0, 1, { 'X' } },
      { 8, 0, 8, 1, { 'Y' } },
    }, false)
    matches('Invalid Helix position', err)
    eq('abc def', api.nvim_get_current_line())
    err = t.pcall_err(
      api.nvim_helix_set_selections,
      0,
      { { 0, 0, 0, 3, false }, { 0, 2, 0, 4, false } },
      1,
      false
    )
    matches('non%-overlapping', err)
  end)

  it('uses ordinary Vim mode in special buffers and allows toggling off', function()
    text({ 'abc' })
    command('set helix')
    eq('h', api.nvim_get_mode().mode)
    command('setlocal buftype=nofile')
    eq('n', api.nvim_get_mode().mode)
    command('setlocal buftype=')
    eq('h', api.nvim_get_mode().mode)
    command('set nohelix')
    eq('n', api.nvim_get_mode().mode)
    feed('x')
    eq('bc', api.nvim_get_current_line())
  end)

  it('preserves independent window selections and tracks unrelated API edits', function()
    text({ 'one two three' })
    command('set helix')
    feed('w')
    local first = api.nvim_get_current_win()
    command('vsplit')
    local second = api.nvim_get_current_win()
    api.nvim_win_set_cursor(second, { 1, 4 })
    feed('w')
    eq({ 'two ' }, selected())
    api.nvim_buf_set_text(0, 0, 0, 0, 0, { 'X' })
    eq({ 0, 1, 0, 5, false }, api.nvim_helix_get_state(first).selections[1])
    api.nvim_set_current_win(first)
    eq({ 'one ' }, selected())
    command('close')
    eq(second, api.nvim_get_current_win())
    eq({ 'two ' }, selected())
  end)

  it('pastes into all selections through the ordinary paste API', function()
    text({ 'one two' })
    command('set helix')
    api.nvim_helix_set_selections(0, { { 0, 0, 0, 3, false }, { 0, 4, 0, 7, false } }, 1, false)
    eq(true, api.nvim_paste('X', false, -1))
    eq('X X', api.nvim_get_current_line())
    feed('u')
    eq('one two', api.nvim_get_current_line())
  end)

  it('renders selections with normal and insert cursor shapes', function()
    local screen = Screen.new(32, 5)
    text({ '(hello)' })
    command('set helix noshowmode')
    api.nvim_win_set_cursor(0, { 1, 3 })
    feed('mim')
    screen:expect({
      grid = [[
      ({17:hell^o})                         |
      {1:~                               }|*3
                                      |
    ]],
      mode = 'normal',
    })
    feed('cX')
    screen:expect({
      grid = [[
      (X^)                             |
      {1:~                               }|*3
                                      |
    ]],
      mode = 'insert',
    })
    eq('i', api.nvim_get_mode().mode)
    eq({ 1, 2 }, api.nvim_win_get_cursor(0))
    feed('<Esc>')
    eq('(X)', api.nvim_get_current_line())
    n.assert_alive()
  end)

  it('moves and deletes complete Unicode graphemes', function()
    text({ 'á👩‍💻z' })
    command('set helix')
    eq({ 'á' }, selected())
    feed('l')
    eq({ '👩‍💻' }, selected())
    feed('d')
    eq('áz', api.nvim_get_current_line())
    feed('u')
    eq('á👩‍💻z', api.nvim_get_current_line())
    eq({ '👩‍💻' }, selected())
    feed('h')
    eq({ 'á' }, selected())
  end)

  it('preserves the desired column across consecutive vertical motions', function()
    text({ 'abcdef', 'a', 'abcdef' })
    command('set helix')
    api.nvim_win_set_cursor(0, { 1, 4 })
    feed('jj')
    eq({ 3, 4 }, api.nvim_win_get_cursor(0))
  end)

  it(
    'uses native undo boundaries for multicursor mappings, arrows, deletion and newline',
    function()
      local function stages(helix)
        n.clear()
        text({ '  a', '  b' })
        command('set autoindent expandtab tabstop=2 shiftwidth=2')
        if helix then
          command('set helix')
          api.nvim_helix_set_selections(
            0,
            { { 0, 2, 0, 3, false }, { 1, 2, 1, 3, false } },
            2,
            false
          )
        else
          local ns = api.nvim_create_namespace('nvim.multicursor')
          api.nvim_buf_set_extmark(0, ns, 0, 2, {})
          api.nvim_win_set_cursor(0, { 2, 2 })
        end
        exec_lua([[vim.keymap.set('i', '(', '()<Left>')]])
        feed('i(X<BS>Y<Right><CR>Z<Esc>')
        local result = { api.nvim_buf_get_lines(0, 0, -1, true) }
        eq({ '  (Y)', '  Za', '  (Y)', '  Zb' }, result[1])
        for _ = 1, 3 do
          feed('u')
          result[#result + 1] = api.nvim_buf_get_lines(0, 0, -1, true)
          if helix then
            eq(2, #api.nvim_helix_get_state(0).selections)
          end
        end
        eq({ '  a', '  b' }, result[#result])
        return result
      end
      local native = stages(false)
      eq(native, stages(true))
    end
  )

  it('runs InsertCharPre once and applies its replacement at every cursor', function()
    text({ 'a', 'b' })
    command('set helix')
    exec_lua([[
      _G.helix_pre = 0
      vim.api.nvim_create_autocmd('InsertCharPre', {callback=function()
        _G.helix_pre = _G.helix_pre + 1
        if vim.v.char == 'x' then vim.v.char = 'XY' end
      end})
    ]])
    feed('Ci' .. 'x<Esc>')
    eq({ 'XYa', 'XYb' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq(1, exec_lua('return _G.helix_pre'))
  end)

  it('uses native completion and retains every compatible cursor', function()
    text({ '', '' })
    command('set helix completeopt=menu,menuone,noselect')
    api.nvim_helix_set_selections(0, { { 0, 0, 0, 0, false }, { 1, 0, 1, 0, false } }, 2, false)
    feed('ihe')
    eq({ 'he', 'he' }, api.nvim_buf_get_lines(0, 0, -1, true))
    exec_lua([[vim.fn.complete(1, {'hello', 'help'})]])
    eq(2, #api.nvim_helix_get_state(0).selections)
    feed('<C-n><C-y><Esc>')
    eq({ 'hello', 'hello' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq('h', api.nvim_get_mode().mode)
  end)

  it('supports built-in snippet placeholders in a native Helix buffer', function()
    text({ '' })
    command('set helix')
    feed('i')
    exec_lua([[vim.snippet.expand('hello ${1:world}!$0')]])
    eq('s', api.nvim_get_mode().mode)
    feed('there')
    eq('hello there!', api.nvim_get_current_line())
    exec_lua('vim.snippet.jump(1)')
    feed('<Esc>')
    eq('h', api.nvim_get_mode().mode)
    eq('hello there!', api.nvim_get_current_line())
  end)

  it('uses native undo branches across several distinct commands', function()
    text({ 'abc' })
    command('set helix')
    feed('iX<Esc>liY<Esc>')
    eq('XYabc', api.nvim_get_current_line())
    feed('u')
    eq('Xabc', api.nvim_get_current_line())
    feed('u')
    eq('abc', api.nvim_get_current_line())
    feed('UU')
    eq('XYabc', api.nvim_get_current_line())
    feed('uiZ<Esc>')
    eq('XZabc', api.nvim_get_current_line())
    feed('uU')
    eq('XZabc', api.nvim_get_current_line())
  end)

  it('selects regex matches and applies one edit to every match', function()
    text({ 'one two one' })
    command('set helix')
    feed('%')
    exec_lua([[vim.helix.select('one')]])
    eq({ 'one', 'one' }, selected())
    feed('cX<Esc>')
    eq('X two X', api.nvim_get_current_line())
    feed('u')
    eq({ 'one', 'one' }, selected())
    exec_lua([[vim.helix.select('^')]]) -- Zero-width anchors terminate.
    n.assert_alive()
  end)

  it('keeps native undo-file compatibility and safely wipes selection buffers', function()
    local file = t.tmpname()
    text({ 'abc' })
    command('set helix')
    feed('iX<Esc>')
    command('wundo! ' .. file)
    command('set nohelix')
    command('rundo ' .. file)
    command('undo')
    eq('abc', api.nvim_get_current_line())
    command('set helix')
    local buf = api.nvim_get_current_buf()
    command('enew!')
    api.nvim_buf_delete(buf, { force = true })
    command('vsplit')
    command('close')
    n.assert_alive()
    os.remove(file)
  end)

  it('loads the example configuration and exercises its native mappings', function()
    exec_lua([[dofile(...)]], t.paths.test_source_path .. '/contrib/helix/init.lua')
    eq(true, api.nvim_get_option_value('helix', {}))
    text({ '(hello)' })
    api.nvim_win_set_cursor(0, { 1, 3 })
    feed('mim')
    eq({ 'hello' }, selected())
    matches('HELIX NORMAL', exec_lua('return vim.helix.statusline()'))
    local first = api.nvim_get_current_buf()
    command('enew!')
    feed('<Space>p')
    eq(first, api.nvim_get_current_buf())
    eq('h', api.nvim_get_mode().mode)
  end)

  it('searches with /, n, N and wraps around the buffer', function()
    text({ 'one two one three one' })
    command('set helix')
    feed('/one<CR>')
    eq({ 1, 10 }, api.nvim_win_get_cursor(0))
    feed('n')
    eq({ 1, 20 }, api.nvim_win_get_cursor(0))
    feed('n')
    eq({ 1, 2 }, api.nvim_win_get_cursor(0))
    feed('N')
    eq({ 1, 20 }, api.nvim_win_get_cursor(0))
    eq({ 'one' }, selected())
  end)

  it('uses named registers and preserves per-selection yank values', function()
    text({ 'one two' })
    command('set helix')
    api.nvim_helix_set_selections(0, { { 0, 0, 0, 3, false }, { 0, 4, 0, 7, false } }, 1, false)
    feed('"ay"ap')
    eq('oneone twotwo', api.nvim_get_current_line())
    eq('one\ntwo', n.fn.getreg('a'))
    n.fn.setreg('a', 'EXT')
    feed('"aR')
    eq('oneEXT twoEXT', api.nvim_get_current_line())
  end)

  describe('register paste', function()
    before_each(function()
      command('set helix')
    end)

    it('pastes a deleted line below the target line and retains native undo/redo', function()
      text({ 'copy me', 'alpha beta', 'omega' })
      feed('xdll')
      eq('copy me\n', n.fn.getreg('"'))
      local before = api.nvim_helix_get_state(0)
      feed('p')
      eq({ 'alpha beta', 'copy me', 'omega' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq({ 'copy me\n' }, selected())
      feed('u')
      eq({ 'alpha beta', 'omega' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq(before.selections, api.nvim_helix_get_state(0).selections)
      feed('U')
      eq({ 'alpha beta', 'copy me', 'omega' }, api.nvim_buf_get_lines(0, 0, -1, true))
    end)

    it('pastes a yanked line above the target with P', function()
      text({ 'copy me', 'alpha beta', 'omega' })
      feed('xy')
      api.nvim_win_set_cursor(0, { 2, 3 })
      feed('P')
      eq({ 'copy me', 'copy me', 'alpha beta', 'omega' }, api.nvim_buf_get_lines(0, 0, -1, true))
    end)

    it('infers linewise paste from external text, including characterwise registers', function()
      for _, case in ipairs({
        { 'first\nsecond\n', { 'alpha beta', 'first', 'second', 'omega' } },
        { 'first\r\nsecond\r\n', { 'alpha beta', 'first', 'second', 'omega' } },
        { 'first\nsecond', { 'alphfirst', 'seconda beta', 'omega' } },
        { 'word', { 'alphworda beta', 'omega' } },
      }) do
        text({ 'alpha beta', 'omega' })
        n.fn.setreg('a', case[1], 'v')
        api.nvim_win_set_cursor(0, { 1, 3 })
        feed('"ap')
        eq(case[2], api.nvim_buf_get_lines(0, 0, -1, true))
      end
    end)

    it('uses newline contents for unnamed clipboard paste and notices external changes', function()
      exec_lua([[
        _G.helix_test_clipboard = {{''}, 'v'}
        _G.helix_test_clipboard_reads = 0
        local function copy(lines, regtype)
          _G.helix_test_clipboard = {lines, regtype}
        end
        local function paste()
          _G.helix_test_clipboard_reads = _G.helix_test_clipboard_reads + 1
          return _G.helix_test_clipboard
        end
        vim.g.clipboard = {
          name = 'Helix paste test',
          copy = {['+'] = copy, ['*'] = copy},
          paste = {['+'] = paste, ['*'] = paste},
        }
        vim.o.clipboard = 'unnamedplus'
      ]])
      text({ 'copy me', 'alpha beta', 'omega' })
      feed('xd')
      exec_lua('_G.helix_test_clipboard_reads = 0')
      feed('ll')
      eq(0, exec_lua('return _G.helix_test_clipboard_reads'))
      feed('p')
      eq('copy me\n', n.fn.getreg('+'))
      eq({ 'alpha beta', 'copy me', 'omega' }, api.nvim_buf_get_lines(0, 0, -1, true))
      feed('u')
      for _, clipboard in ipairs({ { { 'external', '' }, 'v' }, { { 'external', '' }, 'V' } }) do
        exec_lua('_G.helix_test_clipboard = ...', clipboard)
        feed('p')
        eq({ 'alpha beta', 'external', 'omega' }, api.nvim_buf_get_lines(0, 0, -1, true))
        feed('u')
      end
    end)

    it(
      'uses linewise alignment for every fragment when any fragment ends with a newline',
      function()
        text({ 'one', 'two', 'alpha', 'beta', 'end' })
        api.nvim_helix_set_selections(0, { { 0, 0, 1, 0, false }, { 1, 0, 1, 3, false } }, 1, false)
        feed('"ay')
        api.nvim_helix_set_selections(0, { { 2, 1, 2, 2, false }, { 3, 1, 3, 2, false } }, 1, false)
        feed('"aP')
        eq(
          { 'one', 'two', 'one', 'alpha', 'twobeta', 'end' },
          api.nvim_buf_get_lines(0, 0, -1, true)
        )
      end
    )

    it('aligns to the selected lines, excluding a following line at column zero', function()
      text({ 'one', 'two', 'three', 'four' })
      n.fn.setreg('a', 'copy\n', 'v')
      local ranges = { { 0, 1, 2, 0, true } }
      api.nvim_helix_set_selections(0, ranges, 1, true)
      feed('"ap')
      eq({ 'one', 'two', 'copy', 'three', 'four' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq(true, api.nvim_helix_get_state(0).selections[1][5])
      eq(false, api.nvim_helix_get_state(0).extending)
      feed('u')
      eq(ranges, api.nvim_helix_get_state(0).selections)
      feed('"aP')
      eq({ 'copy', 'one', 'two', 'three', 'four' }, api.nvim_buf_get_lines(0, 0, -1, true))
    end)

    it('handles the final line, empty buffers and blank lines without extra blank lines', function()
      n.fn.setreg('a', 'copy\n', 'v')
      for _, case in ipairs({
        { { 'target' }, { 1, 2 }, 'p', { 'target', 'copy' } },
        { { 'target', '' }, { 2, 0 }, 'p', { 'target', '', 'copy' } },
        { { 'target', '' }, { 1, 2 }, 'p', { 'target', 'copy', '' } },
        { { 'target', '' }, { 2, 0 }, 'P', { 'target', 'copy', '' } },
        { { '' }, { 1, 0 }, 'p', { 'copy' } },
        { { '' }, { 1, 0 }, 'P', { 'copy' } },
      }) do
        text(case[1])
        api.nvim_win_set_cursor(0, case[2])
        feed('"a' .. case[3])
        eq(case[4], api.nvim_buf_get_lines(0, 0, -1, true))
        feed('u')
        eq(case[1], api.nvim_buf_get_lines(0, 0, -1, true))
      end
    end)

    it('repeats linewise contents for a paste count', function()
      text({ 'target', 'end' })
      n.fn.setreg('a', 'copy\n', 'v')
      feed('"a3p')
      eq({ 'target', 'copy', 'copy', 'copy', 'end' }, api.nvim_buf_get_lines(0, 0, -1, true))
      feed('u')
      eq({ 'target', 'end' }, api.nvim_buf_get_lines(0, 0, -1, true))
    end)

    it('keeps separate yank fragments and repeats the last for additional selections', function()
      text({ 'one', 'two', 'alpha', 'beta', 'gamma', 'end' })
      api.nvim_helix_set_selections(0, { { 0, 0, 1, 0, false }, { 1, 0, 2, 0, false } }, 1, false)
      feed('"ay')
      api.nvim_helix_set_selections(0, {
        { 2, 1, 2, 2, false },
        { 3, 1, 3, 2, true },
        { 4, 1, 4, 2, false },
      }, 2, false)
      feed('"ap')
      eq(
        { 'one', 'two', 'alpha', 'one', 'beta', 'two', 'gamma', 'two', 'end' },
        api.nvim_buf_get_lines(0, 0, -1, true)
      )
      eq({ 'one\n', 'two\n', 'two\n' }, selected())
      eq(2, api.nvim_helix_get_state(0).primary)
      eq(true, api.nvim_helix_get_state(0).selections[2][5])
    end)

    it('combines coincident linewise insertions without losing fragments or selections', function()
      text({ 'one', 'two', 'target', 'end' })
      api.nvim_helix_set_selections(0, { { 0, 0, 1, 0, false }, { 1, 0, 2, 0, false } }, 1, false)
      feed('"ay')
      local ranges = { { 2, 0, 2, 1, false }, { 2, 3, 2, 4, true } }
      api.nvim_helix_set_selections(0, ranges, 2, false)
      feed('"ap')
      eq({ 'one', 'two', 'target', 'one', 'two', 'end' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq({ 'one\n', 'two\n' }, selected())
      eq(2, api.nvim_helix_get_state(0).primary)
      feed('u')
      eq({ 'one', 'two', 'target', 'end' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq(ranges, api.nvim_helix_get_state(0).selections)
    end)

    it('keeps R as a replacement even when the register ends in a newline', function()
      text({ 'alpha beta', 'end' })
      n.fn.setreg('a', 'copy\n', 'v')
      api.nvim_helix_set_selections(0, { { 0, 0, 0, 5, false } }, 1, false)
      feed('"aR')
      eq({ 'copy', ' beta', 'end' }, api.nvim_buf_get_lines(0, 0, -1, true))
    end)
  end)

  it('normalizes selections after external deletion brings gaps together', function()
    text({ 'one two' })
    command('set helix')
    api.nvim_helix_set_selections(0, { { 0, 0, 0, 3, false }, { 0, 4, 0, 7, true } }, 2, false)
    api.nvim_buf_set_text(0, 0, 0, 0, 7, { '' })
    eq({ { 0, 0, 0, 0, true } }, api.nvim_helix_get_state(0).selections)
    eq(1, api.nvim_helix_get_state(0).primary)
    n.assert_alive()
  end)

  it('respects explicit Vim normal commands and cursor() jumps', function()
    text({ 'one two three' })
    command('set helix')
    command('normal! w')
    eq({ 1, 4 }, api.nvim_win_get_cursor(0))
    eq({ 't' }, selected())
    n.fn.cursor(1, 9)
    eq({ 't' }, selected())
    eq({ 1, 8 }, api.nvim_win_get_cursor(0))
    n.fn.setpos('.', { 0, 1, 2, 0 })
    eq({ 'n' }, selected())
  end)

  it('supports a buffer-local exclusion and emits native mode changes', function()
    text({ 'abc' })
    exec_lua([[
      _G.helix_modes = {}
      vim.api.nvim_create_autocmd('ModeChanged', {callback=function()
        _G.helix_modes[#_G.helix_modes+1] = vim.v.event.new_mode
      end})
      vim.o.helix = true
    ]])
    eq('h', api.nvim_get_mode().mode)
    exec_lua('vim.b.helix = false')
    eq('n', api.nvim_get_mode().mode)
    exec_lua('vim.b.helix = true')
    eq('h', api.nvim_get_mode().mode)
    eq({ 'h', 'n', 'h' }, exec_lua('return _G.helix_modes'))
  end)

  it('streams paste as one transaction and cancels if its buffer changes', function()
    text({ 'one two' })
    command('set helix')
    api.nvim_helix_set_selections(0, { { 0, 0, 0, 3, false }, { 0, 4, 0, 7, false } }, 1, false)
    eq(true, api.nvim_paste('X', false, 1))
    eq('one two', api.nvim_get_current_line())
    eq(true, api.nvim_paste('Y', false, 3))
    eq('XY XY', api.nvim_get_current_line())
    feed('u')
    eq('one two', api.nvim_get_current_line())
    eq(true, api.nvim_paste('START', false, 1))
    command('enew!')
    eq(false, api.nvim_paste('END', false, 3))
    eq('', api.nvim_get_current_line())
  end)

  it('pastes into a search prompt without editing the document', function()
    text({ 'one two one' })
    command('set helix')
    feed('/')
    eq('c', api.nvim_get_mode().mode)
    eq(true, api.nvim_paste('one', false, -1))
    feed('<CR>')
    eq('one two one', api.nvim_get_current_line())
    eq({ 'one' }, selected())
    eq({ 1, 10 }, api.nvim_win_get_cursor(0))
  end)

  it('enables defaults through setup without configuring individual delimiters', function()
    text({ 'hello' })
    exec_lua('vim.helix.setup()')
    eq(true, api.nvim_get_option_value('helix', {}))
    feed('miwms(')
    eq('(hello)', api.nvim_get_current_line())
    feed('u')
    eq('hello', api.nvim_get_current_line())
    eq({ 'hello' }, selected())
    feed('ms/')
    eq('/hello/', api.nvim_get_current_line())
    feed('u')
    feed('ms"')
    eq('"hello"', api.nvim_get_current_line())
  end)

  it('accepts setup mappings as strings, callbacks and disabled keys', function()
    text({ 'hello' })
    exec_lua([[
      vim.g.mapleader = ' '
      vim.keymap.set('n', 'Q', 'dd')
      vim.helix.setup({keymaps={
        ['<leader>s'] = 'ms',
        Q = function() vim.helix.surround('"') end,
        w = false,
      }})
    ]])
    exec_lua("vim.helix.textobject('w')")
    feed(' s[')
    eq('[hello]', api.nvim_get_current_line())
    feed('uQ')
    eq('"hello"', api.nvim_get_current_line())
    feed('u')
    local before = api.nvim_helix_get_state(0).selections
    feed('w')
    eq(before, api.nvim_helix_get_state(0).selections)
    eq('hello', api.nvim_get_current_line())
  end)

  it('replaces double quote surrounds with single quotes through literal mr arguments', function()
    text({ 'say "hello" here' })
    exec_lua([[vim.helix.setup({keymaps={r=false, ['"']=false, ["'"]=false}})]])
    api.nvim_win_set_cursor(0, { 1, 7 })
    command('let @" = "keep register"')
    local before = api.nvim_helix_get_state(0).selections
    feed([[mr"']])
    eq([[say 'hello' here]], api.nvim_get_current_line())
    eq(before, api.nvim_helix_get_state(0).selections)
    eq({ 'l' }, selected())
    eq({ 1, 7 }, api.nvim_win_get_cursor(0))
    eq('h', api.nvim_get_mode().mode)
    eq('keep register', exec_lua([[return vim.fn.getreg('"')]]))
    feed('u')
    eq('say "hello" here', api.nvim_get_current_line())
    eq(before, api.nvim_helix_get_state(0).selections)
    feed('U')
    eq([[say 'hello' here]], api.nvim_get_current_line())
  end)

  it('deletes surrounds without deleting the enclosed selection', function()
    text({ '(hello)' })
    command('set helix')
    feed('mi(md)')
    eq('hello', api.nvim_get_current_line())
    eq({ 'hello' }, selected())
    feed('u')
    eq('(hello)', api.nvim_get_current_line())
    eq({ 'hello' }, selected())
  end)

  it('renders the retained content selection after replacing quote surrounds', function()
    local screen = Screen.new(32, 5)
    text({ '"hello"' })
    command('set helix noshowmode')
    feed([[mi"mr"']])
    screen:expect([[
      '{17:hell^o}'                         |
      {1:~                               }|*3
                                      |
    ]])
  end)

  it('uses bracket aliases and counts for replacing and deleting surrounds', function()
    text({ '((hello))' })
    command('set helix')
    api.nvim_win_set_cursor(0, { 1, 4 })
    feed('2mr)]')
    eq('[(hello)]', api.nvim_get_current_line())
    eq({ 'l' }, selected())
    feed('mr){')
    eq('[{hello}]', api.nvim_get_current_line())
    feed('md}')
    eq('[hello]', api.nvim_get_current_line())
    feed('md]')
    eq('hello', api.nvim_get_current_line())
    feed('u')
    eq('[hello]', api.nvim_get_current_line())
    text({ '((hello))' })
    api.nvim_win_set_cursor(0, { 1, 4 })
    feed('2md(')
    eq('(hello)', api.nvim_get_current_line())
  end)

  it('replaces or deletes the closest enclosing surround with m and a count', function()
    text({ '[("hello")]' })
    command('set helix')
    api.nvim_win_set_cursor(0, { 1, 5 })
    feed([[mrm']])
    eq("[('hello')]", api.nvim_get_current_line())
    feed('2mrm{')
    eq("[{'hello'}]", api.nvim_get_current_line())
    feed('mdm')
    eq('[{hello}]', api.nvim_get_current_line())
    eq({ 'l' }, selected())
  end)

  it(
    'replaces custom surrounds at all cursors and preserves direction and primary through undo',
    function()
      text({ '<em>one</em>', '<em>two</em>' })
      exec_lua([[vim.helix.setup({surrounds={t={'<em>', '</em>'}, b={'**', '**'}}})]])
      api.nvim_helix_set_selections(0, { { 0, 4, 0, 7, false }, { 1, 4, 1, 7, true } }, 2, true)
      local before = api.nvim_helix_get_state(0)
      feed('mrtb')
      eq({ '**one**', '**two**' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq({ 'one', 'two' }, selected())
      eq({ { 0, 2, 0, 5, false }, { 1, 2, 1, 5, true } }, api.nvim_helix_get_state(0).selections)
      eq(2, api.nvim_helix_get_state(0).primary)
      eq('h', api.nvim_get_mode().mode)
      feed('u')
      eq({ '<em>one</em>', '<em>two</em>' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq(before.selections, api.nvim_helix_get_state(0).selections)
      eq(2, api.nvim_helix_get_state(0).primary)
      eq(true, api.nvim_helix_get_state(0).extending)
      feed('U')
      eq({ '**one**', '**two**' }, api.nvim_buf_get_lines(0, 0, -1, true))
      feed('mdb')
      eq({ 'one', 'two' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq({ { 0, 0, 0, 3, false }, { 1, 0, 1, 3, true } }, api.nvim_helix_get_state(0).selections)
      eq(2, api.nvim_helix_get_state(0).primary)
    end
  )

  it('edits a shared surrounding pair once while retaining distinct cursors', function()
    text({ '"one two"' })
    command('set helix')
    api.nvim_helix_set_selections(0, { { 0, 1, 0, 4, true }, { 0, 5, 0, 8, false } }, 2, false)
    feed([[mr"']])
    eq([['one two']], api.nvim_get_current_line())
    eq({ 'one', 'two' }, selected())
    eq(2, api.nvim_helix_get_state(0).primary)
    feed("md'")
    eq('one two', api.nvim_get_current_line())
    eq({ 'one', 'two' }, selected())
    eq({ { 0, 0, 0, 3, true }, { 0, 4, 0, 7, false } }, api.nvim_helix_get_state(0).selections)
    feed('u')
    eq([['one two']], api.nvim_get_current_line())
  end)

  it('rejects conflicting replacements for a delimiter shared by adjacent surrounds', function()
    text({ '/one/two/' })
    command('set helix')
    api.nvim_helix_set_selections(0, { { 0, 1, 0, 4, false }, { 0, 5, 0, 8, true } }, 2, false)
    local before = api.nvim_helix_get_state(0).selections
    feed('mr/(')
    eq('/one/two/', api.nvim_get_current_line())
    eq(before, api.nvim_helix_get_state(0).selections)
    feed("mr/'")
    eq("'one'two'", api.nvim_get_current_line())
    eq({ 'one', 'two' }, selected())
    feed("md'")
    eq('onetwo', api.nvim_get_current_line())
    eq({ 'one', 'two' }, selected())
  end)

  it('replaces more than one native edit batch of surrounds as one undo step', function()
    exec_lua([[
      vim.helix.setup({surrounds={t={'<em>', '</em>'}}})
      local count, selections = 5001, {}
      vim.g.surround_before = string.rep('(x) ', count):sub(1, -2)
      vim.api.nvim_buf_set_lines(0, 0, -1, true, {vim.g.surround_before})
      for i = 1, count do
        local col = (i - 1) * 4 + 1
        selections[i] = {0, col, 0, col + 1, i % 2 == 0}
      end
      vim.api.nvim_helix_set_selections(0, selections, count, false)
      vim.helix.replace_surround('(', 't')
    ]])
    eq(
      true,
      exec_lua([[
        assert(vim.api.nvim_get_current_line() == string.rep('<em>x</em> ', 5001):sub(1, -2))
        local state = vim.api.nvim_helix_get_state(0)
        assert(#state.selections == 5001 and state.primary == 5001)
        for i, s in ipairs(state.selections) do
          local col = (i - 1) * 11 + 4
          assert(vim.deep_equal(s, {0, col, 0, col + 1, i % 2 == 0}))
        end
        return true
      ]])
    )
    feed('u')
    eq(exec_lua('return vim.g.surround_before'), api.nvim_get_current_line())
    eq(5001, api.nvim_helix_get_state(0).primary)
  end)

  it('replaces nested surrounds in one transaction without replacing their contents', function()
    text({ '(a (b) c)' })
    command('set helix')
    api.nvim_helix_set_selections(0, { { 0, 1, 0, 2, false }, { 0, 4, 0, 5, true } }, 2, false)
    local ns = api.nvim_create_namespace('surround-content')
    local mark = api.nvim_buf_set_extmark(0, ns, 0, 4, {})
    feed('mr([')
    eq('[a [b] c]', api.nvim_get_current_line())
    eq({ 'a', 'b' }, selected())
    eq({ 0, 4 }, api.nvim_buf_get_extmark_by_id(0, ns, mark, {}))
    feed('u')
    eq('(a (b) c)', api.nvim_get_current_line())
    eq({ 'a', 'b' }, selected())
    eq(2, api.nvim_helix_get_state(0).primary)
    feed('md(')
    eq('a b c', api.nvim_get_current_line())
    eq({ 'a', 'b' }, selected())
  end)

  it(
    'maps Unicode selections through different delimiter widths and supports direct helpers',
    function()
      text({ '【été👩‍💻】' })
      exec_lua([[vim.helix.setup({surrounds={['é']={'【', '】'}, t={'<em>', '</em>'}}})]])
      feed('mié')
      eq({ 'été👩‍💻' }, selected())
      feed('mré ')
      eq(' été👩‍💻 ', api.nvim_get_current_line())
      exec_lua([[vim.helix.replace_surround(' ', 't')]])
      eq('<em>été👩‍💻</em>', api.nvim_get_current_line())
      eq({ 'été👩‍💻' }, selected())
      exec_lua([[vim.helix.replace_surround('t', 'é')]])
      eq('【été👩‍💻】', api.nvim_get_current_line())
      exec_lua([[vim.helix.delete_surround('é')]])
      eq('été👩‍💻', api.nvim_get_current_line())
      eq({ 'été👩‍💻' }, selected())
      feed('u')
      eq('【été👩‍💻】', api.nvim_get_current_line())
    end
  )

  it(
    'retains selections that include delimiters and handles empty and multiline surrounds',
    function()
      text({ '"hello"' })
      exec_lua([[vim.helix.setup({surrounds={t={'<em>', '</em>'}}})]])
      api.nvim_helix_set_selections(0, { { 0, 0, 0, 7, true } }, 1, false)
      feed('mr"t')
      eq('<em>hello</em>', api.nvim_get_current_line())
      eq({ '<em>hello</em>' }, selected())
      eq(true, api.nvim_helix_get_state(0).selections[1][5])
      feed('mdt')
      eq('hello', api.nvim_get_current_line())
      eq({ 'hello' }, selected())
      text({ '""' })
      feed([[mr"']])
      eq("''", api.nvim_get_current_line())
      feed("md'")
      eq('', api.nvim_get_current_line())
      eq({ '' }, selected())
      text({ '(', '  hello', ')' })
      api.nvim_win_set_cursor(0, { 2, 3 })
      feed('mr([')
      eq({ '[', '  hello', ']' }, api.nvim_buf_get_lines(0, 0, -1, true))
      feed('md[')
      eq({ '', '  hello', '' }, api.nvim_buf_get_lines(0, 0, -1, true))
      eq({ 2, 3 }, api.nvim_win_get_cursor(0))
    end
  )

  it('ignores escaped delimiters and supports literal slash surrounds', function()
    text({ [["a \"b\" c"]] })
    command('set helix')
    api.nvim_win_set_cursor(0, { 1, 5 })
    feed([[mr"']])
    eq([['a \"b\" c']], api.nvim_get_current_line())
    text({ '/usr/local/bin' })
    api.nvim_win_set_cursor(0, { 1, 7 })
    feed("mr/'")
    eq("/usr'local'bin", api.nvim_get_current_line())
    eq({ 'c' }, selected())
  end)

  it('leaves every selection unchanged when one surround is missing', function()
    text({ '"one"', 'two' })
    command('set helix')
    api.nvim_helix_set_selections(0, { { 0, 1, 0, 2, false }, { 1, 1, 1, 2, true } }, 2, false)
    local before = api.nvim_helix_get_state(0).selections
    local tick = api.nvim_buf_get_changedtick(0)
    feed([[mr"']])
    eq({ '"one"', 'two' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq(before, api.nvim_helix_get_state(0).selections)
    feed('md"')
    eq(tick, api.nvim_buf_get_changedtick(0))
    eq(before, api.nvim_helix_get_state(0).selections)
    eq('', exec_lua('return vim.helix.get_state().pending'))
  end)

  it('cancels incomplete surround commands and treats delimiters as literal arguments', function()
    text({ '"one two"' })
    command('set helix')
    api.nvim_win_set_cursor(0, { 1, 2 })
    for _, keys in ipairs({ 'mr<Esc>', 'mr"<Esc>', 'md<Esc>', 'mr<F1>', 'mr"<F1>', 'md<F1>' }) do
      feed(keys)
      eq('"one two"', api.nvim_get_current_line())
      eq('', exec_lua('return vim.helix.get_state().pending'))
    end
    feed('mr"')
    exec_lua([[vim.helix.setup({keymaps={Q='mr'}})]])
    feed([[Q"']])
    eq([['one two']], api.nvim_get_current_line())
    feed("mr'2")
    eq('2one two2', api.nvim_get_current_line())
    feed('md2')
    eq('one two', api.nvim_get_current_line())
  end)

  it('does not create an edit or lose a selection when replacing a pair with itself', function()
    text({ '"hello"' })
    command('set helix')
    feed('mi"')
    local before = api.nvim_helix_get_state(0).selections
    local tick = api.nvim_buf_get_changedtick(0)
    local sequence = exec_lua('return vim.fn.undotree().seq_last')
    feed('mr""')
    eq('"hello"', api.nvim_get_current_line())
    eq(before, api.nvim_helix_get_state(0).selections)
    eq(tick, api.nvim_buf_get_changedtick(0))
    eq(sequence, exec_lua('return vim.fn.undotree().seq_last'))
  end)

  it('uses a custom pair for adding, selecting and undoing at all cursors', function()
    text({ 'one', 'two' })
    exec_lua([[vim.helix.setup({surrounds={t={'<em>', '</em>'}}})]])
    api.nvim_helix_set_selections(0, { { 0, 0, 0, 3, false }, { 1, 0, 1, 3, true } }, 2, false)
    feed('mst')
    eq({ '<em>one</em>', '<em>two</em>' }, api.nvim_buf_get_lines(0, 0, -1, true))
    feed('u')
    eq({ 'one', 'two' }, selected())
    eq(2, api.nvim_helix_get_state(0).primary)
    eq(true, api.nvim_helix_get_state(0).selections[2][5])
    feed('mstmim')
    eq({ 'one', 'two' }, selected())
    feed('mat')
    eq({ '<em>one</em>', '<em>two</em>' }, selected())
    feed('mit')
    eq({ 'one', 'two' }, selected())
  end)

  it('handles custom symmetric markers, nesting and duplicate pair aliases', function()
    exec_lua([[vim.helix.setup({surrounds={b={'**', '**'}, q={'"', '"'}, t={'<em>', '</em>'}}})]])
    text({ '**hello**' })
    api.nvim_win_set_cursor(0, { 1, 8 })
    feed('mib')
    eq({ 'hello' }, selected())
    feed('mab')
    eq({ '**hello**' }, selected())
    text({ '("hello")' })
    api.nvim_win_set_cursor(0, { 1, 4 })
    feed('2mim')
    eq({ '"hello"' }, selected())
    text({ '[<em>hello</em>]' })
    api.nvim_win_set_cursor(0, { 1, 7 })
    feed('mim')
    eq({ 'hello' }, selected())
    feed('2mim')
    eq({ '<em>hello</em>' }, selected())
    exec_lua([[vim.helix.setup({surrounds={['(']={'«', '»'}, ['é']={'【', '】'}}})]])
    text({ 'hello' })
    feed('miwms)')
    eq('«hello»', api.nvim_get_current_line())
    feed('mi(')
    eq({ 'hello' }, selected())
    text({ 'hello' })
    feed('miwmsé')
    eq('【hello】', api.nvim_get_current_line())
    feed('mié')
    eq({ 'hello' }, selected())
  end)

  it('validates setup before changing options, mappings or custom pairs', function()
    eq(
      true,
      exec_lua([[
      local mappings = vim.api.nvim_get_keymap('h')
      for _, opts in ipairs({
        {enabled='yes'}, {surrounds={c={'', '*/'}}},
        {surrounds={c={'/*', '*/', 'extra'}}},
        {surrounds={c={'/*\n', '*/'}}}, {surrounds={c={'/*', 42}}},
        {surrounds={word={'(', ')'}}}, {surrounds={m={'(', ')'}}},
        {keymaps={Q=42}}, {keymaps={['']='ms('}}, {unknown=true},
      }) do
        assert(not pcall(vim.helix.setup, opts))
        assert(not vim.o.helix)
        assert(vim.deep_equal(mappings, vim.api.nvim_get_keymap('h')))
      end
      assert(not pcall(vim.helix.textobject, ''))
      return true
    ]])
    )
  end)

  it('keeps command arguments literal when their keys have Helix mappings', function()
    text({ '(hello)' })
    exec_lua([[vim.helix.setup({keymaps={i=false, w=false, ['(']=false}})]])
    api.nvim_win_set_cursor(0, { 1, 3 })
    feed('miw')
    eq({ 'hello' }, selected())
    feed('mi(')
    eq({ 'hello' }, selected())
    text({ 'hello' })
    feed('miwms(')
    eq('(hello)', api.nvim_get_current_line())
  end)

  it('keeps the actual primary cursor after native Insert movement', function()
    text({ 'hello' })
    command('set helix')
    feed('i<Right><Right><Right>X<Esc>')
    eq('helXlo', api.nvim_get_current_line())
    eq({ 'X' }, selected())
    eq({ 1, 3 }, api.nvim_win_get_cursor(0))
  end)

  it('preserves cursors at column zero when leaving multicursor Insert', function()
    text({ '', '' })
    command('set helix')
    api.nvim_helix_set_selections(0, { { 0, 0, 0, 0, false }, { 1, 0, 1, 0, false } }, 2, false)
    feed('i<Esc>')
    eq(2, #api.nvim_helix_get_state(0).selections)
    eq({ 2, 0 }, api.nvim_win_get_cursor(0))
  end)

  it('applies native Insert controls at every cursor without collapsing the collection', function()
    text({ 'one', 'two' })
    command('set helix')
    api.nvim_helix_set_selections(0, { { 0, 0, 0, 3, false }, { 1, 0, 1, 3, false } }, 1, false)
    feed('aX<C-u>Y<Esc>')
    eq(2, #api.nvim_helix_get_state(0).selections)
    eq({ 'oneY', 'twoY' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq({ 'Y', 'Y' }, selected())
    feed('u')
    eq({ 'one', 'two' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq(2, #api.nvim_helix_get_state(0).selections)
    command('set nohelix shiftwidth=2')
    text({ '    one' })
    api.nvim_win_set_cursor(0, { 1, 4 })
    feed('i<C-d>X<Esc>')
    local native = api.nvim_get_current_line()
    command('set helix')
    text({ '    one', '    two' })
    api.nvim_helix_set_selections(0, { { 0, 4, 0, 7, false }, { 1, 4, 1, 7, false } }, 1, false)
    feed('i<C-d>X<Esc>')
    eq({ native, '  Xtwo' }, api.nvim_buf_get_lines(0, 0, -1, true))
    eq(2, #api.nvim_helix_get_state(0).selections)
  end)

  it('uses native Unicode case conversion for selection transforms', function()
    text({ 'Été Σ' })
    command('set helix')
    feed('%`')
    eq('été σ', api.nvim_get_current_line())
    feed('<A-`>')
    eq('ÉTÉ Σ', api.nvim_get_current_line())
    feed('~')
    eq('été σ', api.nvim_get_current_line())
  end)

  it('uses native word classes for Unicode punctuation, emoji and iskeyword', function()
    text({ 'été—bleu' })
    command('set helix')
    feed('w')
    eq({ 'été' }, selected())
    feed('w')
    eq({ '—' }, selected())
    feed('w')
    eq({ 'bleu' }, selected())
    text({ 'ab👩‍💻cd' })
    feed('w')
    eq({ 'ab' }, selected())
    feed('w')
    eq({ '👩‍💻' }, selected())
    feed('w')
    eq({ 'cd' }, selected())
    text({ 'one-two' })
    command('setlocal iskeyword+=-')
    feed('miw')
    eq({ 'one-two' }, selected())
  end)

  it('cancels pending command arguments when configuring or changing buffers', function()
    text({ 'hello' })
    exec_lua([[vim.helix.setup({keymaps={w='l'}})]])
    feed('mi')
    command('enew!')
    text({ 'one' })
    feed('w')
    eq({ 1, 1 }, api.nvim_win_get_cursor(0))
    feed('mi')
    exec_lua([[vim.helix.setup({keymaps={Q='ms('}})]])
    feed('Q')
    eq('o(n)e', api.nvim_get_current_line())
  end)

  it('does not insert a special key name as a surround delimiter', function()
    text({ 'hello' })
    command('set helix')
    feed('miwms<F1>')
    eq('hello', api.nvim_get_current_line())
    eq('', exec_lua('return vim.helix.get_state().pending'))
  end)

  it('preserves native Alt shortcuts instead of expanding them to Escape and a key', function()
    text({ 'one', 'two', 'three' })
    command('set helix')
    api.nvim_win_set_cursor(0, { 3, 0 })
    feed('<A-C>')
    eq(2, #api.nvim_helix_get_state(0).selections)
    feed('<A-;>')
    eq(true, api.nvim_helix_get_state(0).selections[1][5])
    feed('<A-,>')
    eq(1, #api.nvim_helix_get_state(0).selections)
  end)

  it('retains usable selection highlights after a theme reload', function()
    exec_lua('vim.helix.setup()')
    command('colorscheme default')
    eq('Visual', api.nvim_get_hl(0, { name = 'HelixSelection' }).link)
    eq('Cursor', api.nvim_get_hl(0, { name = 'HelixCursor' }).link)
  end)

  it('copies custom configuration and permits disable, re-enable and registry reset', function()
    text({ 'one' })
    exec_lua([[
      local pairs = {c={'/*', '*/'}}
      vim.helix.setup({surrounds=pairs})
      pairs.c[1] = 'CHANGED'
    ]])
    feed('miwmsc')
    eq('/*one*/', api.nvim_get_current_line())
    feed('u')
    exec_lua('vim.helix.setup({enabled=false})')
    eq('n', api.nvim_get_mode().mode)
    exec_lua('vim.helix.setup({})')
    feed('miwmsc')
    eq('/*one*/', api.nvim_get_current_line())
    feed('u')
    exec_lua('vim.helix.setup({surrounds={}})')
    feed('miwmsc')
    eq('conec', api.nvim_get_current_line())
  end)
end)
