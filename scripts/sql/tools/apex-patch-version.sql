-- Oracle APEX 26.2 patch version query

select *
                   from apex_patches
                  where patch_number = 40040466
                  order by installed_on;