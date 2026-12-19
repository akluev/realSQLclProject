BEGIN
    FOR c1 IN (SELECT version_no FROM apex_release) LOOP
        apex_instance_admin.set_parameter(
            p_parameter => 'IMAGE_PREFIX',
            p_value     => 'https://static.oracle.com/cdn/apex/' || c1.version_no || '/'
        );
    END LOOP;
    COMMIT;
END;
/

SELECT apex_instance_admin.get_parameter('IMAGE_PREFIX') AS image_prefix
/