'use strict';
'require view';
'require rpc';
'require ui';

var callStatus = rpc.declare({ object: 'bootswitch', method: 'status', expect: { } });
var callQwrt = rpc.declare({ object: 'bootswitch', method: 'qwrt', expect: { } });
var callImmortal = rpc.declare({ object: 'bootswitch', method: 'immortal', expect: { } });

function formatBytes(n) {
	n = parseInt(n || 0, 10);
	if (!n)
		return '未知';
	return (n / 1024 / 1024).toFixed(2) + ' MiB';
}

function isTrue(v) {
	return v === true || v === 'true' || v === 1 || v === '1';
}

function slotLabel(k) {
	return k === 'qwrt' ? 'QWRT' : (k === 'immortal' ? 'ImmortalWrt' : (k || '未知'));
}

function switchTo(fn, name) {
	if (!confirm('确定切换到 ' + name + ' 并重启？\n\n切换后会写入「待确认」标记：新系统启动并网络就绪后自动确认；\n若启动失败或 180 秒内未就绪，将自动回滚到当前系统。\n\n切换期间请勿断电。'))
		return Promise.resolve();

	return fn().then(function(res) {
		if (res && res.error) {
			ui.addNotification(null, E('p', {}, _('切换失败：') + res.error), 'error');
			return;
		}
		ui.addNotification(null, E('p', {}, _('正在切换到 ') + name + _(' 并重启…（新系统会在启动后自动确认，失败自动回滚）')), 'info');
	}).catch(function(err) {
		ui.addNotification(null, E('p', {}, _('切换请求失败：') + err), 'error');
	});
}

return view.extend({
	load: function() {
		return callStatus();
	},

	render: function(status) {
		var current = (status && status.current) ? status.current : '未知';
		var slot = (status && status.slot) ? status.slot : '?';
		var target = (status && status.target) ? status.target : '未知';
		var targetSlot = (status && status.target_slot) ? status.target_slot : '?';
		var targetOk = isTrue(status && status.target_ok);
		var kernelBytes = (status && status.target_kernel_bytes) ? status.target_kernel_bytes : 0;
		var pendingTry = (status && status.pending_try) ? status.pending_try : '';
		var pendingPrev = (status && status.pending_prev) ? status.pending_prev : '';
		var pendingTries = (status && status.pending_tries !== undefined && status.pending_tries !== null) ? String(status.pending_tries) : '';

		var qwrtDisabled = (current === 'QWRT') || (current !== 'ImmortalWrt');
		var immortalDisabled = (current === 'ImmortalWrt') || (current !== 'QWRT');

		if (!targetOk) {
			qwrtDisabled = true;
			immortalDisabled = true;
		}

		var pendingText = pendingTry
			? (_('待确认 ') + slotLabel(pendingTry) + '（失败将回滚至 ' + slotLabel(pendingPrev) + '，剩余重试 ' + (pendingTries === '' ? '0' : pendingTries) + ' 次）')
			: _('正常（无待确认切换）');

		return E('div', { class: 'cbi-map' }, [
			E('h2', {}, _('系统切换')),
			E('div', { class: 'cbi-section' }, [
				E('p', {}, [ _('当前系统：'), E('strong', {}, current + '（Slot ' + slot + '）') ]),
				E('p', {}, [ _('目标系统：'), E('strong', {}, target + '（Slot ' + targetSlot + '）') ]),
				E('p', {}, [ _('目标内核：'), E('strong', {}, formatBytes(kernelBytes)) ]),
				E('p', {}, [ _('目标校验：'), E('strong', {
					style: targetOk ? 'color:green' : 'color:red'
				}, targetOk ? _('通过') : _('失败')) ]),
				E('p', {}, [ _('启动确认：'), E('strong', {
					style: pendingTry ? 'color:#e67e22' : 'color:green'
				}, pendingText) ]),
				E('p', {}, _('切换会备份 U-Boot 环境、写入 bootargs/bootcmd 与分区标志、设置待确认标记并立即重启。新系统启动后 90 秒左右自动确认（需网络已就绪）；若多次启动失败或 180 秒内未就绪，会自动回滚到原系统。请勿断电。')),
				E('div', { style: 'margin-top:1em' }, [
					E('button', {
						class: 'cbi-button cbi-button-apply',
						disabled: qwrtDisabled ? true : null,
						click: ui.createHandlerFn(this, function() {
							return switchTo(callQwrt, 'QWRT');
						})
					}, _('切换到 QWRT')),
					' ',
					E('button', {
						class: 'cbi-button cbi-button-reset',
						disabled: immortalDisabled ? true : null,
						click: ui.createHandlerFn(this, function() {
							return switchTo(callImmortal, 'ImmortalWrt');
						})
					}, _('切换到 ImmortalWrt'))
				]),
				targetOk ? '' : E('p', { style: 'color:red;margin-top:1em' }, _('目标分区校验失败，已禁止切换；请检查 p21/p22 内核与 p23/p24 根文件系统。'))
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});