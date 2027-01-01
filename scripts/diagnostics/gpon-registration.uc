#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-2.0-only
// ucode gpon-registration.uc [seconds]. Observe GPON registration on the ONU.
// status-json contains credentials. Never print it, stderr or parser errors.
'use strict';

const fs = require('fs');
const fields = ['deact', 'dis_sn', 'fifo_recov', 'o5_recov', 'omci_rx', 'omci_tx'];
let reason = 'arguments', interrupted = false;

function number(x, limit) {
	if (type(x) === 'string') {
		const n = int(x, 10);
		if (type(n) !== 'int' || sprintf('%d', n) !== x)
			die('format');
		x = n;
	}
	if (type(x) !== 'int' || x < 0 || x > limit)
		die('range');
	return x;
}

function stack() {
	const legacy = !!fs.access('/sys/module/npu_pon');
	const nnp = !!fs.access('/sys/module/nnp');
	if (legacy === nnp)
		die('ambiguous');
	return nnp ? 'nnp' : 'npu_pon';
}

function read_status() {
	reason = 'module';
	const module = stack();
	reason = 'command';
	const p = fs.popen('exec /bin/busybox timeout -s KILL 4 /usr/sbin/zte-ponctl status-json 2>/dev/null', 'r');
	if (!p)
		die('open');
	let raw;
	try { raw = p.read(131073); }
	catch (e) { p.close(); die('read'); }
	const rc = p.close();
	if (type(raw) === 'string' && length(raw) > 131072) {
		reason = 'oversize';
		die('length');
	}
	if (rc !== 0)
		die('exit');
	reason = 'empty';
	if (type(raw) !== 'string' || !length(trim(raw)))
		die('empty');
	reason = 'module';
	if (module !== stack())
		die('change');
	reason = 'schema';
	const status = json(raw);
	if (type(status) !== 'object' || status.schema_version !== 2 || type(status.driver) !== 'object')
		die('schema');
	const d = status.driver;
	if (d.present === false || d.initialized === '0') {
		reason = 'inactive';
		die('inactive');
	}
	if (d.present !== true || d.initialized !== '1' || type(d.mode) !== 'string')
		die('driver');
	if (d.mode !== 'gpon') {
		reason = 'mode';
		die('mode');
	}
	reason = 'fields';
	// Use the driver snapshot, not the separately queried daemon or flow list.
	return {
		module, state: number(d.onu_state_num, 7), los: number(d.rx_los, 1),
		ready: number(d.service_ready, 1), flows: number(d.flow_count, 32),
		deact: number(d.deactivate_cnt, 4294967295), dis_sn: number(d.disable_sn_cnt, 4294967295),
		fifo_recov: number(d.omci_fifo_recoveries, 4294967295),
		o5_recov: number(d.o5_stall_recoveries, 4294967295),
		omci_rx: number(d.omci_rx_cnt, 4294967295), omci_tx: number(d.omci_tx_cnt, 4294967295)
	};
}

function configured(s) {
	return s.state === 5 && s.ready === 1 && s.flows > 0;
}

function emit(row) {
	print(row, '\n');
	fs.stdout.flush();
}

function now() {
	const t = clock(true);
	return t[0] * 1000 + int(t[1] / 1000000);
}

function watch() {
	const duration = number(ARGV[0] ?? '21600', 43200);
	if (length(ARGV) > 1 || duration < 1)
		die('duration');
	const start = now(), end = start + duration * 1000;
	let stats = {
		valid: 0, errors: 0, breaks: 0, omitted: 0, ready_edges: 0, lost_edges: 0,
		first_configured: null, latest_transition: null, last_valid: null, last_error: null,
		first_valid: null, o5_entries: 0, o5_exits: 0, o5_unconfigured: 0,
		compared_pairs: 0, deltas: {}
	};
	for (let k in fields)
		stats.deltas[k] = 0;
	let previous = null, failures = 0, budget = 32;
	while (!interrupted && now() < end) {
		const due = now() + 10000;
		let s = null;
		try { s = read_status(); }
		catch (e) {
			// A failed read is a gap. Never infer an edge across it.
			previous = null;
			failures++;
			stats.errors++;
			stats.last_error = { ms: now() - start, reason };
			if (failures === 1 && budget > 0) {
				emit({ event: 'gap', error: stats.last_error });
				budget--;
			}
			else if (failures === 1)
				stats.omitted++;
			if (failures >= 3)
				break;
		}
		if (s) {
			stats.valid++;
			s.ms = now() - start;
			stats.last_valid = s;
			if (!stats.first_valid)
				stats.first_valid = s;
			if (s.state === 5 && !configured(s))
				stats.o5_unconfigured++;
			let event = failures ? 'resume' : 'initial';
			failures = 0;
			if (previous && (previous.module !== s.module ||
			                 length(filter(fields, k => s[k] < previous[k])))) {
				event = 'discontinuity';
				stats.breaks++;
				previous = null;
			}
			// Count only adjacent, comparable samples, even after the event budget runs out.
			if (previous) {
				stats.compared_pairs++;
				for (let k in fields)
					stats.deltas[k] += s[k] - previous[k];
				if (previous.state !== 5 && s.state === 5)
					stats.o5_entries++;
				if (previous.state === 5 && s.state !== 5)
					stats.o5_exits++;
				if (configured(s) !== configured(previous)) {
					if (configured(s)) {
						event = 'configured';
						stats.ready_edges++;
					}
					else {
						event = 'lost';
						stats.lost_edges++;
					}
					stats.latest_transition = { event, previous, current: s };
				}
				else if (s.state !== previous.state || s.los !== previous.los ||
				         s.ready !== previous.ready || s.flows !== previous.flows ||
				         s.deact !== previous.deact || s.dis_sn !== previous.dis_sn ||
				         s.fifo_recov !== previous.fifo_recov || s.o5_recov !== previous.o5_recov)
					event = 'change';
				else
					event = null;
			}
			if (configured(s) && !stats.first_configured)
				stats.first_configured = { previous, current: s };
			if (event && budget > 0) {
				emit({ event, previous, current: s });
				budget--;
			}
			else if (event)
				stats.omitted++;
			previous = s;
		}
		const delay = min(due, end) - now();
		if (!interrupted && delay > 0)
			sleep(delay);
	}
	const failed = failures > 0 || (!interrupted && !stats.valid);
	emit({ event: 'summary', elapsed_ms: now() - start, failed, interrupted, stats });
	return failed;
}

let failed = true;
try {
	signal('INT', () => { interrupted = true; });
	signal('TERM', () => { interrupted = true; });
	failed = watch();
}
catch (e) {
	emit({ event: 'error', reason });
}
if (failed)
	exit(1);
