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
        var m = new form.Map('taskplan', _('定时执行任务'), 
            _('<b>原【定时设置】包括定时任务执行和启动任务执行。预设了重启、关机、网络重启、释放内存、系统清理、网络共享、网络关闭、自动检测断网重连、MWAN3负载均衡检测重连、自定义脚本等10余种功能</b></br>') +
            _('N1-N5为连续，N1、N3、N5为不连续，*/N表示每N小时或每N分钟。星期只能0~6，小时只能0~23，分钟只能0~59，不可用时间为48小时。'));

        var s = m.section(form.TypedSection, 'global');
        s.anonymous = true;

        var e = s.option(form.TextValue, 'customscript', _('编辑自定义脚本'));
        e.description = _('【自定义脚本】任务类型的Shell命令');
        e.rows = 5;
        e.default = '#!/bin/bash\n# Add your commands here';
        e.optional = false;

        e = s.option(form.TextValue, 'customscript2', _('编辑自定义脚本2'));
        e.description = _('【自定义脚本2】任务类型的Shell命令');
        e.rows = 5;
        e.default = '#!/bin/bash\n# Add your commands here';
        e.optional = false;

        var ss = m.section(form.TypedSection, 'stime', '');
        ss.addremove = true;
        ss.anonymous = true;
        ss.sortable = true;
        ss.template = 'cbi/tblsection';

        var remarks = ss.option(form.Value, 'remarks', _('备注'));
        remarks.optional = false;

        var enable = ss.option(form.Flag, 'enable', _('启用'));
        enable.rmempty = false;
        enable.default = 1;

        var stype = ss.option(form.ListValue, 'stype', _('定时类型'));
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
        stype.default = 1;

        var month = ss.option(form.Value, 'month', _('月份(0~11)'));
        month.rmempty = false;
        month.default = '*';
        month.datatype = 'string';

        var week = ss.option(form.Value, 'week', _('星期(0~6)'));
        week.rmempty = true;
        week.value('*', _('每天'));
        week.value('0', _('星期日'));
        week.value('1', _('星期一'));
        week.value('2', _('星期二'));
        week.value('3', _('星期三'));
        week.value('4', _('星期四'));
        week.value('5', _('星期五'));
        week.value('6', _('星期六'));
        week.default = '*';
        week.datatype = 'string';

        var hour = ss.option(form.Value, 'hour', _('小时(0~23)'));
        hour.description = _('1-8是从1点到8点的连续时间；11、12、16点钟不连续；*/3表示每3小时一次；*每小时。');
        hour.rmempty = false;
        hour.default = 0;
        hour.datatype = 'string';

        var minute = ss.option(form.Value, 'minute', _('分钟(0~59)'));
        minute.description = _('1-30是连续的1-30分钟；7,8,9分钟不连续；*/5表示每5分钟一次；*每分钟。');
        minute.rmempty = false;
        minute.default = 0;
        minute.datatype = 'string';

        m.apply_on_parse = true;
        m.on_after_apply = function() {
            return callExec('/etc/init.d/taskplan start').then(function() {
                ui.addNotification(null, E('p', {}, _('任务已更新')));
            });
        };

        return m.render();
    }
});
