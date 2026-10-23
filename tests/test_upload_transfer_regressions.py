from __future__ import annotations

import sqlite3
from pathlib import Path
from types import SimpleNamespace

import pytest
from imagefind.jobs import JobRetry
from imagefind.openlist_native import OpenListNativeService
from imagefind.remote import PermanentTransferError, crypt_safe_filename, crypt_safe_key
from imagefind.storage import StorageService
from imagefind.uploads import UploadService


@pytest.mark.parametrize('name', ['中' * 55 + '.mp4', 'a' * 169 + '.mp4', '短片.mp4'])
def test_encrypted_names_fit_local_filesystem_and_keep_extension(name):
    safe = crypt_safe_filename(name)
    assert len(safe.encode()) <= 143
    assert safe.endswith('.mp4')
    assert crypt_safe_filename(safe) == safe
    padded = (len(safe.encode()) // 16 + 1) * 16
    assert (padded * 8 + 4) // 5 <= 255
    assert crypt_safe_filename('中' * 55 + '甲.mp4') != crypt_safe_filename('中' * 55 + '乙.mp4')


def test_long_directories_are_explicit_errors_and_conflict_names_fit():
    with pytest.raises(PermanentTransferError, match='目录名称过长'):
        crypt_safe_key('中' * 50 + '/clip.mp4')
    service = object.__new__(StorageService)
    occupied = []
    def exists(_connector, key):
        occupied.append(key)
        return len(occupied) < 3
    service._remote_exists = exists
    result = service._remote_conflict_key(None, 'a' * 139 + '.mp4', 'rename', encrypted=True)
    assert len(result.encode()) <= 143
    assert len(set(occupied)) == 3


def test_local_preparation_failures_stop_after_six_failures(tmp_path):
    conn = sqlite3.connect(':memory:')
    conn.row_factory = sqlite3.Row
    conn.execute('CREATE TABLE uploads (id TEXT, status TEXT, phase TEXT, failure_stage TEXT, '
                 'retry_count INTEGER, next_retry_at TEXT, error TEXT, external_error TEXT, message TEXT, '
                 'updated_at TEXT, external_task_id TEXT, external_state INTEGER, external_progress REAL)')
    conn.execute("INSERT INTO uploads(id,retry_count) VALUES('upload',0)")
    payload = tmp_path / 'original.part'
    payload.write_bytes(b'original')
    service = object.__new__(UploadService)
    service.db = SimpleNamespace(write_with_retry=lambda callback: callback(conn))
    service.openlist_native = None
    delays = []
    for attempt in range(1, 7):
        upload = dict(conn.execute('SELECT * FROM uploads').fetchone())
        upload.update(temp_path=str(payload), external_attempts=0)
        if attempt < 6:
            with pytest.raises(JobRetry) as error:
                service._native_retry(upload, RuntimeError('rclone 本地加密失败'))
            delays.append(error.value.delay_seconds)
        else:
            with pytest.raises(RuntimeError, match='加密失败'):
                service._native_retry(upload, RuntimeError('rclone 本地加密失败'))
        row = conn.execute('SELECT * FROM uploads').fetchone()
        assert row['retry_count'] == attempt
    assert delays == [5, 15, 60, 300, 900]
    assert row['status'] == 'failed'
    assert row['next_retry_at'] is None
    assert payload.read_bytes() == b'original'
    with pytest.raises(RuntimeError):
        service._native_retry({**upload, 'retry_count': 0}, PermanentTransferError('名称过长'))
    assert conn.execute('SELECT status FROM uploads').fetchone()[0] == 'failed'
    conn.close()


def test_partial_encryption_is_replaced_without_touching_original(tmp_path):
    original = tmp_path / 'original'
    original.write_bytes(b'original')
    stage = tmp_path / 'stage'
    partial = stage / 'upload' / 'encrypted' / 'partial'
    partial.parent.mkdir(parents=True)
    partial.write_bytes(b'incomplete')
    def encrypt(_source, path, _key, output):
        assert not output.exists()
        assert path.read_bytes() == b'original'
        output.mkdir()
        target = output / 'ciphertext'
        target.write_bytes(b'complete')
        return target
    service = object.__new__(OpenListNativeService)
    service.sources = SimpleNamespace(get=lambda _: {}, rclone=SimpleNamespace(encrypt_to_local=encrypt))
    service.configuration = lambda _: SimpleNamespace(local_staging_path=stage, encrypted=True,
                                                      source_path='local', target_path='cloud')
    result = service.prepare('source', 'upload', 'clip.mp4', original)
    assert Path(result['local_path']).read_bytes() == b'complete'
    assert original.read_bytes() == b'original'


def test_local_stage_distinguishes_waiting_hashing_and_indeterminate_encryption():
    base = dict(id='upload', status='transferring', storage_backend='openlist_native',
                size_bytes=100, bytes_received=100, progress=0)
    waiting = UploadService._public({**base, 'phase': 'queued'})
    assert waiting['stages'][1]['state'] == 'pending'
    hashing = UploadService._public({**base, 'phase': 'local_processing', 'progress': 0.5})
    assert hashing['stages'][1]['progress'] == 0.5
    assert hashing['stages'][1]['state'] == 'active'
    encrypting = UploadService._public({**base, 'phase': 'encrypting'})
    assert encrypting['stages'][1]['indeterminate'] is True
