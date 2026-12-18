"""Choose a bounded analysis window from the entire eligible, account-scoped pool."""
import hashlib
from datetime import datetime


def select_pet_candidates(rows, history=None, seed='', limit=8):
    history = history or {}
    unique = {row['sha256']: row for row in rows}
    remaining = list(unique.values())
    result = []

    def usage(row):
        return history.get(row['sha256'], {}).get('count', 0)

    def tie(row):
        return hashlib.sha256((seed + row['sha256']).encode()).hexdigest()

    def numeric(value):
        try:
            return float(value or 0)
        except (TypeError, ValueError):
            try:
                return datetime.fromisoformat(str(value).replace('Z', '+00:00')).timestamp()
            except (ValueError, TypeError):
                return 0

    # Rotate only among already-eligible photos; never override admission/identity rules.
    def captured(row):
        value = numeric(row.get('creationTime') or row.get('taken_at') or row.get('created_at'))
        return value / 1000 if value > 100000000000 else value

    ranks = [
        lambda r: (usage(r), -numeric(r.get('quality')), tie(r)),
        lambda r: (usage(r), -captured(r), tie(r)),
        lambda r: (usage(r), tie(r)),
    ]
    while remaining and len(result) < limit:
        rank = ranks[len(result) % len(ranks)]
        chosen = min(remaining, key=rank)
        result.append(chosen)
        remaining.remove(chosen)
    return result


def record_pet_usage(history, photo_ids, now):
    result = dict(history or {})
    for photo_id in set(photo_ids):
        previous = result.get(photo_id, {})
        result[photo_id] = {'count': previous.get('count', 0) + 1, 'last_used': now}
    return result
