\pset pager off
select job_id,job_name,job_group,invoke_target,status,cron_expression from carmonit.sys_job where invoke_target like 'trackTask%' order by job_id;
select count(*) from carmonit.car_suspicious;
select count(*) from carmonit.car_suspicious where car_no='赣A9T25T';
