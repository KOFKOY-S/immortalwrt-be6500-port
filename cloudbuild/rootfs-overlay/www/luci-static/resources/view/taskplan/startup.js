'use strict';
'require view';
'require form';
'require ui';
'require uci';
'require rpc';

'require fs';

var callExec = function() {
    return fs.exec("/etc/init.d/taskplan", [ "start" ]).catch(function() {});
};

return view.extend({
    load: function() {
        return uci.load('taskplan');
    },

    render: function(data) {
        var m = new form.Map('taskplan', _('开机启动任务'), 
            _('<b>原【定时设置】包括定时任务执行和启动任务执行。预设了重启、关机、网络重启、释放内存、系统清理、网络共享、网络关闭、自动检测断网重连、MWAN3负载均衡检测重连、自定义脚本等10余种功能</b></br>') +
            _('在启动时执行的任务，启动延迟时间单位为秒。'));

        var s = m.section(form.TypedSection, 'global');
        s.anonymous = true;

        var e = s.option(form.TextValue, 'customscript', _('编辑自定义脚本'));
        e.description = _('Shell commands for Customscript task type');
        e.rows = 5;
        e.default = '#!/bin/sh\n# Add your commands here';
        e.optional = false;

        e = s.option(form.TextValue, 'customscript2', _('编辑自定义脚本2'));
        e.description = _('Shell commands for Customscript2 task type');
        e.rows = 5;
        e.default = '#!/bin/sh\n# Add your commands here';
        e.optional = false;

        var ls = m.section(form.TypedSection, 'ltime', '');
        ls.addremove = true;
        ls.anonymous = true;
        ls.sortable = true;
        ls.template = 'cbi/tblsection';

        var remarks = ls.option(form.Value, 'remarks', _('备注'));
        remarks.optional = false;

        var enable = ls.option(form.Flag, 'enable', _('启用'));
        enable.rmempty = false;
        enable.default = 1;

        var stype = ls.option(form.ListValue, 'stype', _('启动类型'));
        stype.description = _('系统启动时要执行的操作');
        stype.value(1, _('定时重启'));
        stype.value(2, _('定时关机'));
        stype.value(3, _('定时重启网络'));
        stype.value(4, _('定时重启Samba'));
        stype.value(5, _('定时重启WAN'));
        stype.value(6, _('定时关闭WAN'));
        stype.value(7, _('定时清理内存'));
        stype.value(8, _('定时系统清理'));
        stype.value(9, _('定时断网重连'));
        stype.value(10, _('定时断网重启'));
        stype.value(11, _('定时重启MWAN3'));
        stype.value(13, _('定时开启WiFi'));
        stype.value(14, _('定时关闭WiFi'));
        stype.value(12, _('定时 自定义脚本'));
        stype.value(15, _('定时 自定义脚本2'));
        stype.value(17, _("低功耗模式开启"));
        stype.value(18, _("低功耗模式关闭"));
        stype.default = 12;

        var delay = ls.option(form.Value, 'delay', _('延迟启动(秒)'));
        delay.description = _('启动后等待执行的秒数');
        delay.datatype = 'uinteger';
        delay.default = 10;
        delay.optional = false;

        m.apply_on_parse = true;
        m.on_after_apply = function() {
            return callExec('/etc/init.d/taskplan start').then(function() {
                ui.addNotification(null, E('p', {}, _('任务已更新')));
            });
        };

        return m.render();
    }
});
