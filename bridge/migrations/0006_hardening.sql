-- Rate-limit watch pairing per network (hashed IP, never the IP itself).
ALTER TABLE watch_pairings ADD COLUMN ip_hash TEXT;
CREATE INDEX watch_pairings_ip ON watch_pairings (ip_hash, status, expires_at);
