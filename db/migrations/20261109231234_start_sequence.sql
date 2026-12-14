-- migrate:up
CREATE SEQUENCE links_shorts_code_seq START WITH 14000000;

-- migrate:down

DROP SEQUENCE links_shorts_code_seq;