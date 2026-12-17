-- Match Resources/Info.plist. Raise only when the corresponding release is
-- available to users. This does not change plan allowances.
update public.app_config set value='"0.1.0"'::jsonb,updated_at=now()
where key='min_app_version';
