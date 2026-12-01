import copy
import json
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path

from agent_meter.applications import application_usage
from agent_meter.collector import SnapshotService, coverage_matrix, safe_collect
from agent_meter.model import COVERAGE_METRICS, METRICS, SCHEMA_VERSION, SourceError, failed_source, metric, source, timestamp
from agent_meter.server import load_or_create_token, make_server


def sample(now=1000):
    s=source('codex','account',now)
    s['metrics']['quota']=metric([{'used_percent':10,'remaining_percent':90}])
    app={'name':'Codex','provider':'codex','installed':True}
    return {'schema_version':SCHEMA_VERSION,'collected_at':timestamp(now),'sources':[s],
            'coverage':coverage_matrix([app],[s]),'coverage_summary':{'applications':1}}


class ServiceTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.now=1000;self.calls=0

    def tearDown(self):self.tmp.cleanup()

    def service(self,collect_fn=None):
        def capture(config,now):self.calls+=1;return sample(now)
        return SnapshotService({'runtime_dir':self.tmp.name,'cache_ttl_seconds':120},collect_fn or capture,lambda:self.now)

    def test_cache_expiry_and_defensive_copy(self):
        s=self.service();a=s.get();a['sources'][0]['status']='corrupted'
        self.assertEqual(s.get()['sources'][0]['status'],'available')
        self.assertEqual(self.calls,1)
        self.now+=121;s.get();self.assertEqual(self.calls,2)

    def test_concurrent_reads_only_collect_once(self):
        s=self.service();threads=[threading.Thread(target=s.get) for _ in range(8)]
        for t in threads:t.start()
        for t in threads:t.join()
        self.assertEqual(self.calls,1)

    def test_slow_collection_keeps_its_full_cache_lifetime_after_completion(self):
        def slow(config,now):
            self.calls+=1
            self.now+=125
            return sample(now)
        service=self.service(slow)
        fresh=service.get()
        cached=service.get()
        self.assertEqual(self.calls,1)
        self.assertEqual(cached['collected_at'],fresh['collected_at'])
        self.assertTrue(cached['served_from_cache'])
        self.now+=120
        self.assertFalse(service.get()['served_from_cache'])
        self.assertEqual(self.calls,2)

    def test_overlapping_forced_refreshes_share_one_collection(self):
        collecting=threading.Event()
        queued=threading.Event()
        release=threading.Event()
        real_lock=threading.Lock()

        class TrackedCollectionLock:
            def __enter__(self):
                if collecting.is_set():queued.set()
                real_lock.acquire()

            def __exit__(self,*args):
                real_lock.release()

        def slow(config,now):
            self.calls+=1
            collecting.set()
            release.wait(3)
            return sample(now)

        service=self.service(slow)
        service.collect_lock=TrackedCollectionLock()
        responses=[]
        threads=[threading.Thread(target=lambda:responses.append(service.get(force=True))) for _ in range(2)]
        threads[0].start()
        try:
            self.assertTrue(collecting.wait(3))
            threads[1].start()
            self.assertTrue(queued.wait(3))
        finally:
            release.set()
            for thread in threads:
                if thread.ident is not None:thread.join(3)
        self.assertEqual(self.calls,1)
        self.assertCountEqual([response['served_from_cache'] for response in responses],[False,True])
        self.assertFalse(service.get(force=True)['served_from_cache'])
        self.assertEqual(self.calls,2)

    def test_persisted_snapshot_is_display_only(self):
        payload=sample()
        payload['rewards']={'accounts':[{'id':'old-reward'}]}
        path=Path(self.tmp.name)/'snapshot.json'
        path.write_text(json.dumps(payload),encoding='utf-8')
        service=self.service()
        offline=SnapshotService({'runtime_dir':self.tmp.name,'local_only':True})
        self.assertIsNone(offline.snapshot_for_display())
        display=service.snapshot_for_display()
        self.assertTrue(display['served_from_cache'])
        self.assertTrue(display['restored_from_disk'])
        self.assertEqual(display['sources'][0]['status'],'stale')
        self.assertEqual(display['sources'][0]['metrics']['quota']['value'][0]['remaining_percent'],90)
        self.assertNotIn('rewards',display)
        self.assertIsNone(service.peek())
        self.assertEqual(self.calls,0)
        self.assertEqual(service.get()['sources'][0]['status'],'available')
        self.assertNotIn('restored_from_disk',service.snapshot_for_display())
        self.assertEqual(self.calls,1)

    def test_broken_or_incompatible_persisted_snapshot_is_ignored(self):
        path=Path(self.tmp.name)/'snapshot.json'
        for value in ('broken JSON',json.dumps({**sample(),'schema_version':-1}),
                      json.dumps({**sample(),'collected_at':{}})):
            with self.subTest(value=value[:14]):
                path.write_text(value,encoding='utf-8')
                self.assertIsNone(self.service().snapshot_for_display())

    def test_config_setters_do_not_wait_for_a_slow_collection(self):
        release=threading.Event()
        def slow(config,now):
            release.wait(10)
            return sample(now)
        s=SnapshotService({'runtime_dir':self.tmp.name,'cache_ttl_seconds':120},slow,lambda:self.now)
        done=[]
        reader=threading.Thread(target=lambda:done.append(s.get()))
        reader.start();time.sleep(.05)
        started=time.monotonic()
        s.set_web_sessions({'claude':[{'cookie':'x'}]})
        elapsed=time.monotonic()-started
        release.set();reader.join(10)
        self.assertEqual(done[0]['schema_version'],SCHEMA_VERSION)
        self.assertLess(elapsed,2)

    def test_invalidation_survives_an_in_flight_collection(self):
        gate=threading.Event();seen=[]
        def slow(config,now):
            initial=config.get('web_sessions')   # read at entry, like the real collect()
            gate.wait(10)
            seen.append(initial)
            return sample(now)
        s=SnapshotService({'runtime_dir':self.tmp.name,'cache_ttl_seconds':120},slow,lambda:self.now)
        reader=threading.Thread(target=s.get);reader.start();time.sleep(.05)
        s.set_web_sessions({'claude':[{'cookie':'NEW'}]})
        gate.set();reader.join(10)
        self.assertEqual(seen,[None])          # the running collect kept the old config
        s.get()                                 # within TTL, but invalidated by the setter
        self.assertEqual(seen,[None,{'claude':[{'cookie':'NEW'}]}])

    def test_failed_refresh_retains_previous_measurement_as_stale(self):
        def fetch(config,now):
            if now==1000:return sample(now)
            out=sample(now);out['sources']=[failed_source('codex','account',now,'connection_failed')];return out
        s=self.service(fetch);s.get();self.now=1200
        out=s.get()
        self.assertEqual(out['sources'][0]['status'],'stale')
        self.assertEqual(out['sources'][0]['observed_at']['epoch_seconds'],1000)
        self.assertEqual(out['sources'][0]['metrics']['quota']['status'],'stale')
        self.assertEqual(out['coverage'][0]['fields']['quota']['status'],'stale')
        self.assertEqual(out['coverage_summary']['available_fields'],0)

    def test_stale_recovery_keeps_fresh_local_tokens(self):
        def fetch(config,now):
            out=sample(now)
            if now!=1000:
                failed=failed_source('kimi','account',now,'connection_failed')
                failed['metrics']['tokens']=metric({'periods':{'all':{'totals':{'requests':5}}}})
                out['sources']=[out['sources'][0],failed]
            else:
                kimi=source('kimi','account',now)
                kimi['metrics']['quota']=metric([{'bucket':'limit5h','used_percent':10}])
                kimi['metrics']['tokens']=metric({'periods':{'all':{'totals':{'requests':4}}}})
                out['sources']=[out['sources'][0],kimi]
            return out
        s=self.service(fetch);s.get();self.now=1200
        kimi=[x for x in s.get()['sources'] if x['id']=='kimi'][0]
        self.assertEqual(kimi['status'],'stale')                       # account part rolled back
        self.assertEqual(kimi['metrics']['quota']['status'],'stale')
        self.assertEqual(kimi['metrics']['tokens']['status'],'available')   # local history stays fresh
        self.assertEqual(kimi['metrics']['tokens']['value']['periods']['all']['totals']['requests'],5)

    def test_atomic_snapshot_permissions(self):
        self.service().get()
        p=Path(self.tmp.name)/'snapshot.json'
        self.assertEqual(p.stat().st_mode&0o777,0o600)
        self.assertEqual(json.loads(p.read_text())['schema_version'],SCHEMA_VERSION)

    def test_source_error_isolated_and_private_message_not_exposed(self):
        def fn():raise RuntimeError('Authorization: secret-value private URL')
        out=safe_collect('x','account',1000,fn)
        self.assertEqual(out['status'],'error')
        self.assertNotIn('secret-value',json.dumps(out))

    def test_coverage_uses_the_local_token_source(self):
        s=source('codex','account',1000);s['metrics']['tokens']=metric({'periods':{'all':{'groups':[{'app':'codex','total_tokens':100}]}}})
        matrix=coverage_matrix([{'name':'Codex','provider':'codex','installed':True}],[s])
        self.assertEqual(matrix[0]['fields']['tokens']['source'],'codex')
        self.assertEqual(matrix[0]['fields']['tokens']['status'],'available')

    def test_application_projection_separates_archives_and_account_sources(self):
        direct=source("minimax_code","account",1000)
        direct["metrics"]["tokens"]=metric({"periods":{"all":{"totals":{"total_tokens":20,"requests":1}}}})
        archive=source("imported_history","local_imported_history",1000)
        archive["metrics"]["tokens"]=metric({"periods":{"all":{"groups":[
            {"app":"mcode","total_tokens":5,"requests":1},{"app":"pi","total_tokens":8,"requests":2}]}}})
        ignored=copy.deepcopy(direct)
        ignored["id"]="codexbar:minimax_code"
        sources=[direct,archive,ignored]
        usage=application_usage(sources)
        mini=usage["minimax_code"]["all"]
        self.assertEqual((mini["total_tokens"],mini["direct"]["tokens"],mini["history"]["tokens"]),(25,20,5))
        matrix={r["application"]["application_id"]:r for r in coverage_matrix([],sources)}
        self.assertEqual(matrix["pi"]["fields"]["tokens"]["source"],"imported_history")
        self.assertEqual(matrix["minimax_code"]["application"]["discovery_kind"],"local_ledger")
        self.assertFalse(matrix["minimax_code"]["application"]["installed"])

    def test_account_change_does_not_restore_old_quota(self):
        def fetch(config,now):
            out=sample(now)
            if now>1000:
                out["sources"]=[failed_source("codex","account",now,"connection_failed")]
            return out
        service=self.service(fetch)
        service.set_web_sessions({"codex":[{"label":"A"}]})
        service.get()
        self.now+=1
        service.set_web_sessions({"codex":[{"label":"B"}]})
        self.assertIsNone(service.get()["sources"][0]["metrics"]["quota"]["value"])

    def test_unsupported_apps_have_all_field_gaps(self):
        matrix=coverage_matrix([{'name':'Unknown','provider':'unknown','installed':True}],[])
        self.assertEqual(len(matrix[0]['fields']),len(COVERAGE_METRICS))
        self.assertTrue(all(x['status']=='not_supported' for x in matrix[0]['fields'].values()))

    def test_reset_forecast_is_not_a_per_application_coverage_axis(self):
        # The forecast feature must not show up as a gap on every application.
        self.assertNotIn('reset_forecast',METRICS[:len(COVERAGE_METRICS)])
        matrix=coverage_matrix([{'name':'Unknown','provider':'unknown','installed':True}],[])
        for name in ('reset_forecast','known_reset_countdown'):
            self.assertIn(name,METRICS)
            self.assertNotIn(name,matrix[0]['fields'])


class HTTPTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.token=load_or_create_token(Path(self.tmp.name)/'api.token')
        self.service=SnapshotService({'runtime_dir':self.tmp.name},lambda config,now:sample(now))
        self.server=make_server(self.service,self.token,0)
        self.thread=threading.Thread(target=self.server.serve_forever,daemon=True);self.thread.start()
        self.url='http://127.0.0.1:'+str(self.server.server_address[1])

    def tearDown(self):
        self.server.shutdown();self.server.server_close();self.thread.join();self.tmp.cleanup()

    def request(self,path,auth=True,**headers):
        if auth:headers['Authorization']='Bearer '+self.token
        req=urllib.request.Request(self.url+path,headers=headers)
        opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
        return opener.open(req,timeout=3)

    def test_authenticated_snapshot(self):
        with self.request('/v1/snapshot') as r:
            self.assertEqual(r.status,200);self.assertEqual(json.load(r)['schema_version'],6)

    def test_health_schema_version_matches_snapshot(self):
        with self.request('/v1/health') as r:health=json.load(r)
        with self.request('/v1/snapshot') as r:snapshot=json.load(r)
        self.assertEqual(health['schema_version'],snapshot['schema_version'])
        self.assertEqual(health['schema_version'],6)

    def test_no_auth_denied(self):
        with self.assertRaises(urllib.error.HTTPError) as ctx:self.request('/v1/snapshot',False)
        self.assertEqual(ctx.exception.code,401)

    def test_cached_snapshot_and_diagnostic_routes_do_not_refresh(self):
        def boom(config,now):raise AssertionError('read-only projection must not collect')
        self.service.collect_fn=boom
        with self.assertRaises(urllib.error.HTTPError) as ctx:self.request('/v1/snapshot/cached')
        self.assertEqual(ctx.exception.code,404)
        ctx.exception.close()
        for path in ('/v1/status','/v1/periods/week','/v1/periods/month','/v1/sync/history'):
            with self.subTest(path=path), self.request(path) as response:
                self.assertEqual(response.status,200)
                self.assertIsInstance(json.load(response),dict)
        self.assertIsNone(self.service.peek())

    def test_cached_snapshot_returns_the_latest_measurement_without_refresh(self):
        self.service.get()
        with self.service.lock:self.service.last_refresh=None
        def boom(config,now):raise AssertionError('cached snapshot must not collect')
        self.service.collect_fn=boom
        with self.request('/v1/snapshot/cached') as response:
            data=json.load(response)
            self.assertTrue(data['served_from_cache'])
            self.assertEqual(data['sources'][0]['metrics']['quota']['value'][0]['remaining_percent'],90)

    def test_sync_history_uses_the_display_snapshot_day_until_collection_advances(self):
        from datetime import datetime

        from agent_meter.model import DISPLAY_ZONE
        from agent_meter.sync_store import replace_device

        now = datetime(2026, 12, 1, 23, 58, tzinfo=DISPLAY_ZONE).timestamp()
        self.service.clock = lambda: now
        self.service.get()
        now += 300
        peer = 'b' * 32
        replace_device(self.tmp.name, {'device': peer, 'rows': [
            {'date': '2026-12-01', 'device': peer, 'model': 'glm-5.3', 'total_tokens': 10},
            {'date': '2026-12-02', 'device': peer, 'model': 'glm-5.3', 'total_tokens': 20},
        ]})
        with self.request('/v1/sync/history') as response:
            usage = json.load(response)['usage']
        self.assertEqual(usage['through_day'], '2026-12-01')
        self.assertEqual(usage['periods']['today']['totals']['total_tokens'], 10)
        self.assertEqual(usage['periods']['all']['totals']['total_tokens'], 30)
        self.service.get()
        with self.request('/v1/sync/history') as response:
            usage = json.load(response)['usage']
        self.assertEqual(usage['through_day'], '2026-12-02')
        self.assertEqual(usage['periods']['today']['totals']['total_tokens'], 20)

    def test_origin_and_rebinding_denied(self):
        for headers in [{'Origin':'https://example.com'},{'Host':'attacker.invalid'}]:
            with self.assertRaises(urllib.error.HTTPError) as ctx:self.request('/v1/snapshot',**headers)
            self.assertEqual(ctx.exception.code,403)

    def test_unknown_endpoint_not_found(self):
        with self.assertRaises(urllib.error.HTTPError) as ctx:self.request('/v1/consume-reset-card')
        self.assertEqual(ctx.exception.code,404)

    def test_token_not_printed_or_in_snapshot(self):
        with self.request('/v1/snapshot') as r:self.assertNotIn(self.token,r.read().decode())
        self.assertEqual((Path(self.tmp.name)/'api.token').stat().st_mode&0o777,0o600)

    def test_export_json_and_csv_project_the_cached_snapshot(self):
        from agent_meter.export_data import CSV_COLUMNS
        with self.request('/v1/snapshot'):pass
        with self.request('/v1/export/json') as r:
            self.assertEqual(r.status,200)
            payload=json.load(r)
        self.assertEqual(payload['schema'],1)
        self.assertEqual(payload['timezone'],'Asia/Shanghai')
        self.assertIsInstance(payload['usage_daily'],list)
        with self.request('/v1/export/csv') as r:
            self.assertEqual(r.status,200)
            self.assertEqual(r.headers['Content-Type'],'text/csv; charset=utf-8')
            header=r.readline().decode().strip()
        self.assertEqual(header,','.join(CSV_COLUMNS))

    def test_export_never_triggers_collection(self):
        def boom(config,now):raise AssertionError('export must not collect')
        server=make_server(SnapshotService({'runtime_dir':self.tmp.name},boom),self.token,0)
        thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
        url='http://127.0.0.1:'+str(server.server_address[1])
        try:
            req=urllib.request.Request(url+'/v1/export/json',headers={'Authorization':'Bearer '+self.token})
            opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
            with opener.open(req,timeout=3) as r:payload=json.load(r)
            self.assertEqual(payload['usage_daily'],[])
        finally:
            server.shutdown();server.server_close();thread.join()

    def test_forecast_announcement_and_landings_endpoints(self):
        body=json.dumps({'announced_at':1794272349,'note':'manual test'}).encode()
        req=urllib.request.Request(self.url+'/v1/forecast/announcement',data=body,
                                   headers={'Authorization':'Bearer '+self.token,'Content-Type':'application/json'})
        opener=urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with opener.open(req,timeout=3) as r:
            self.assertEqual(r.status,200)
            event=json.load(r)
        self.assertEqual(event['origin'],'manual')
        with opener.open(req,timeout=3) as r:
            again=json.load(r)
        self.assertEqual(again['post_id'],event['post_id'])
        bad=json.dumps({'announced_at':'not-a-time'}).encode()
        req=urllib.request.Request(self.url+'/v1/forecast/announcement',data=bad,
                                   headers={'Authorization':'Bearer '+self.token,'Content-Type':'application/json'})
        with self.assertRaises(urllib.error.HTTPError) as ctx:opener.open(req,timeout=3)
        self.assertEqual(ctx.exception.code,400)
        with self.request('/v1/forecast/landings') as r:
            self.assertEqual(r.status,200)
            scorecard=json.load(r)
        self.assertEqual(scorecard['n_records'],0)
