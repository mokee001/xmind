"""Daily variety within the validated first-layer pool; no raw-photo fallback."""
def select_daily(rows, count, preferred=(), avoided=()):
    preferred, avoided = set(preferred), set(avoided)
    families = [('person', 'portrait', 'selfie', 'group'), ('pet', 'cat', 'dog'),
                ('landscape', 'nature', 'city', 'beach', 'travel'), ('food',), ('flower', 'indoor')]
    def category(photo):
        tags = set(photo.get('tags', []))
        return next((i for i, group in enumerate(families) if tags.intersection(group)), len(families))
    remaining = sorted(rows, key=lambda p: (p.get('filename') in avoided,
                      -bool(preferred.intersection(p.get('tags', []))), -float(p.get('quality') or 0), p['id']))
    chosen, used = [], {}
    while remaining and len(chosen) < count:
        # Preference is a soft boost, exclusions were already enforced by the caller.
        index, item = min(enumerate(remaining), key=lambda pair: (pair[1].get('filename') in avoided,
                   -bool(preferred.intersection(pair[1].get('tags', []))), used.get(category(pair[1]), 0), pair[0]))
        chosen.append(item); remaining.pop(index)
        used[category(item)] = used.get(category(item), 0) + 1
    return chosen
