--  Data written before 1.0.0 names things after the old product: stored
--  fields, spool markers, cookies, the generated greeting, static paths.
--  The server writes the neutral word only and reads both, until the data
--  written the old way has expired; then this package goes.
--  The fork also reads what Stabbypossum 1.4.33 left behind: its static
--  paths, login page, generated greeting and environment variables, so an
--  instance can move to Dasyure without converting its data or deployment.
package Dasyure_Legacy_Names
  with SPARK_Mode
is
   pragma Pure;

   Current_Word : constant String := "instance";
   Legacy_Word  : constant String := "xenomorph";

   Legacy_Product       : constant String := "Xenomorph";
   Legacy_Static_Prefix : constant String := "/static/xenomorph/";
   Legacy_Login_Path    : constant String := "/oauth/xenomorph-ui-login";

   Previous_Product       : constant String := "Stabbypossum";
   Previous_Static_Prefix : constant String := "/static/stabbypossum/";
   Previous_Login_Path    : constant String := "/oauth/stabbypossum-ui-login";
   Previous_Basedir_Var   : constant String := "STABBYPOSSUM_BASEDIR";
   Previous_Config_Var    : constant String := "STABBYPOSSUM_CONFIG";
   Previous_Build_Var     : constant String := "STABBYPOSSUM_BUILD";
end Dasyure_Legacy_Names;
