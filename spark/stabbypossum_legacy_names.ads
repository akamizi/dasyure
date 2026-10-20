--  Data written before 1.0.0 names things after the old product: stored
--  fields, spool markers, cookies, the generated greeting, static paths.
--  The server writes the neutral word only and reads both, until the data
--  written the old way has expired; then this package goes.
package Stabbypossum_Legacy_Names
  with SPARK_Mode
is
   pragma Pure;

   Current_Word : constant String := "instance";
   Legacy_Word  : constant String := "xenomorph";

   Legacy_Product       : constant String := "Xenomorph";
   Legacy_Static_Prefix : constant String := "/static/xenomorph/";
   Legacy_Login_Path    : constant String := "/oauth/xenomorph-ui-login";
end Stabbypossum_Legacy_Names;
